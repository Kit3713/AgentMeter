#pragma once

#include <QHash>
#include <QString>
#include <atomic>
#include <chrono>
#include <memory>
#include <optional>

// Admission is decided at the start of a worker, not when a busy thread
// pool queues it. Only the owner thread changes the cooldown map. The
// worker can retain its ticket after the window is closed.
class QuotaSchedule {
public:
    using Clock = std::chrono::steady_clock;
    struct Attempt {
        const QString key;
        const int kind;
        explicit Attempt(const QString &key, int kind) : key(key), kind(kind) {}
        bool begin(Clock::time_point now = Clock::now()) {
            State expected = State::Queued;
            if (!state.compare_exchange_strong(expected, State::Running)) return false;
            started = now;
            return true;
        }

    private:
        friend class QuotaSchedule;
        enum class State { Queued, Running, Revoked };
        std::atomic<State> state{State::Queued};
        std::optional<Clock::time_point> started;
    };
    using Ticket = std::shared_ptr<Attempt>;

    bool idle() const { return !stopping && !active; }
    std::optional<Clock::time_point> last(const QString &key) const {
        const auto entry = starts.constFind(key);
        if (entry == starts.cend()) return std::nullopt;
        return entry.value();
    }
    bool eligible(const QString &key, Clock::time_point now = Clock::now()) const {
        const auto previous = last(key);
        return idle() && (!previous || now - *previous >= std::chrono::minutes(3));
    }
    Ticket queue(const QString &key, int kind) {
        if (!eligible(key)) return {};
        active = std::make_shared<Attempt>(key,kind);
        return active;
    }
    void revoke(int kind) {
        if (active && active->kind == kind) active->state = Attempt::State::Revoked;
    }
    void stop() {
        stopping = true;
        if (active) active->state = Attempt::State::Revoked;
    }
    // Read the worker's start time only after QFuture reports completion.
    QString finished() {
        if (!active) return {};
        auto done = std::move(active);
        if (done->started) starts[done->key] = *done->started;
        return done->state == Attempt::State::Running ? done->key : QString();
    }

private:
    QHash<QString,Clock::time_point> starts;
    Ticket active;
    bool stopping = false;
};
