"""Verify desktop measurement inputs, CLI results and filtered exports against a fixed event ledger."""

import argparse
from bisect import bisect_left
from collections import Counter, defaultdict
import csv
import datetime as dt
import hashlib
import io
import json
import math
import os
from pathlib import Path
import re
import subprocess
import tempfile


START = int(dt.datetime(2025, 1, 14, 12, 47, 11, tzinfo=dt.timezone.utc).timestamp())
END = START + 900
PREVIOUS = START - 900
CANARY = "private-response-canary-172"
PREFIX = "matrix-"
PAID, FREE, GAP = "matrix-paid", "matrix-free", "matrix-gap"
LOCAL, STUDIO, SERVED = "matrix-ollama", "matrix-studio", "matrix-vllm"
OUTCOMES = "completed limited tool-stop blocked failed other-stop".split()
UNITS = {
    "tokens": "total uncached input cached output write thinking average-uncached peak-uncached "
              "peak-input peak-output tokens-per-active-minute peak-minute average-input average-output "
              "long-input cache-5m cache-1h audio-input audio-output accepted-prediction rejected-prediction tool-prompt",
    "records": "responses cache-reads long-prompts peak-records-minute " + " ".join(OUTCOMES),
    "calls": "searches fetches tool-calls",
    "%": "cache-rate output-share thinking-share write-share",
    "ms": "turn-ms ttft-ms load-ms eval-ms prefill-ms total-ms queue-ms",
    "tokens/s": "decode-tps prefill-tps reported-tps",
    "seconds": "longest-gap span-seconds",
    "minutes": "active-minutes",
    "microUSD": "api-microusd",
}
METRICS = {metric: unit for unit, names in UNITS.items() for metric in names.split()}


def iso(t):
    return dt.datetime.fromtimestamp(t, dt.timezone.utc).isoformat()


def seed(root):
    """Write real input formats and a separate, normalized ledger for the oracle."""
    files = defaultdict(list)
    ledger = []

    def add(folder, event, at, model, fresh, cache, output, **observed):
        files[folder].append(event)
        # None means that the producer omitted the counter. Cache writes are
        # already part of fresh input, and thinking is already part of output.
        row = {"at": at, "model": model, "input": fresh, "cached": cache, "output": output,
               "local": folder.startswith("local/"), **observed}
        if model == PAID:
            row["api-microusd"] = 8 * (fresh - observed["write"]) + 2 * cache + 24 * output + (
                10 * observed["cache-5m"] + 16 * observed["cache-1h"])
        if model == FREE:
            row["api-microusd"] = 0
        ledger.append(row)

    def claude(at, name, fresh, cached, outcome, short=0, long=0, helper=False):
        reason = ["end_turn", "max_tokens", "tool_use", "refusal", "failed", "unexpected"][outcome]
        tools = [{"type": "tool_use", "id": "t", "input": {"text": CANARY}}] if outcome == 2 else []
        message = {"id": name, "model": PAID, "stop_reason": reason,
                   "content": [{"type": "text", "text": CANARY}, *tools],
                   "usage": {"input_tokens": fresh, "cache_read_input_tokens": cached,
                             "cache_creation_input_tokens": short + long, "output_tokens": 20,
                             "cache_creation": {"ephemeral_5m_input_tokens": short,
                                                "ephemeral_1h_input_tokens": long},
                             "server_tool_use": {"web_search_requests": len(tools), "web_fetch_requests": 2 * len(tools)}}}
        file = ".claude/projects/" + ("board/subagents/worker.jsonl" if helper else "board.jsonl")
        add(file, {"type": "assistant", "timestamp": iso(at), "message": message},
            at, PAID, fresh + short + long, cached, 20, write=short + long, stop=OUTCOMES[outcome],
            **{"cache-5m": short, "cache-1h": long, "tool-calls": len(tools),
               "searches": len(tools), "fetches": 2 * len(tools)})
        if helper:
            files[file].append(files[file][-1])  # A duplicate ID must not alter any count.

    # Four active earlier windows give the incident detector a known baseline.
    for window in range(1, 5):
        for i in range(3):
            claude(START - 900 * window + i * 100, f"base-{window}-{i}", 1000, 9000, 0)
    for i, outcome in enumerate([4, 4, 4, 3, 3, 3, 1, 0, 5]):
        claude(START + i * 30, f"response-{i}", {0: 150_000, 1: 100_000}.get(i, 500), 0, outcome)
    claude(END - 1, "helper", 100, 50, 2, 20, 5, helper=True)
    claude(END, "excluded", 900_000, 100, 0)

    local_file = "local/run.jsonl"
    for start, side in [(PREVIOUS, "old"), (START, "new")]:
        # One mixed session accesses a measured-zero model and an unpriced one.
        file = ".codex/sessions/work.jsonl"
        for i, model in enumerate([FREE, GAP, GAP]):
            at, key = start + 340 + 75 * i, f"{side}-{i}"
            tokens = {"input_tokens": 40, "output_tokens": 12}
            if i == 0:
                tokens.update(cached_input_tokens=0, reasoning_output_tokens=0, cache_write_input_tokens=0)
            payload = {"response_id": key, "model": model, "usage": tokens, "turn_id": key}
            add(file, {"type": "token_usage_record", "timestamp": iso(at), "payload": payload},
                at, model, 40, 0 if i == 0 else None, 12,
                **({"write": 0, "thinking": 0, "ttft-ms": 0, "turn-ms": 500} if i == 0 else {}))
            if i == 0:
                files[file].append({"type": "event_msg", "timestamp": iso(at + 1),
                                    "payload": {"type": "task_complete", "turn_id": key,
                                                "time_to_first_token_ms": 0, "duration_ms": 500}})
        for i in range(10):
            at = start + 500 + (1 if i == 1 else 35 * i)  # Two requests share a timeline bin.
            duration = 80 if side == "old" else (160 if i == 0 else 320)
            wait, first = i * 4, [0, 10, 120, 250, 251, 270, 300, 450, 700, 10500][i]
            metadata = {"runtime": "ollama", "runtime_version": "1.0", "model_revision": "m1",
                        "host_id": "abcdeffedcba1234", "platform": "linux", "quantization": "Q4",
                        "context_tokens": 4096, "concurrency": 1, "queue_depth": 0, "state": "warm",
                        "queue_ms": wait, "request_energy_wh": 0.5}
            event = {"id": f"{side}-timed-{i}", "model": LOCAL, "created": at, "done": True, "prompt": CANARY,
                     "prompt_eval_count": 20, "prompt_eval_cached_count": 8, "prompt_eval_duration": 60_000_000,
                     "eval_count": 8, "eval_duration": duration * 1_000_000, "load_duration": 0,
                     "time_to_first_token_ms": first, "total_duration": (first + duration + 60) * 1_000_000,
                     "agentmeter": metadata}
            add(local_file, event, at, LOCAL, 12, 8, 8, **{
                "ttft-ms": first, "eval-ms": duration, "prefill-ms": 60, "load-ms": 0,
                "total-ms": first + duration + 60, "queue-ms": wait, "decode-tps": (8, duration),
                "prefill-tps": (12, 60)})
        for i, speed in enumerate([23.75, 16.25]):
            at = start + 366 + i * 47
            event = {"response_id": f"{side}-studio-{i}", "model_instance_id": STUDIO, "created": at,
                     "stats": {"input_tokens": 10, "total_output_tokens": 8, "reasoning_output_tokens": 3,
                               "tokens_per_second": speed, "time_to_first_token_seconds": 0.125}}
            add(local_file, event, at, STUDIO, 10, None, 8, thinking=3, **{"ttft-ms": 125, "reported-tps": speed})
        at = start + 625
        served = {"id": side + "-served", "model": SERVED, "created": at,
                  "usage": {"input_tokens": 50, "output_tokens": 21},
                  "metrics": {"time_to_first_token_ms": 85, "time_to_first_content_token_ms": 120.5,
                              "generation_time_ms": 500, "queue_time_ms": 6, "mean_itl_ms": 25,
                              "tokens_per_second": 31.25}}
        # vLLM measures intervals after the first token, separately from overall speed.
        add(local_file, served, at, SERVED, 50, None, 21, **{
            "ttft-ms": 85, "first-content-ms": 120.5, "eval-ms": 500, "queue-ms": 6,
            "decode-tps": (20, 500), "inter-token-ms": 25, "overall-tps": 31.25})
        at = start + 120
        audio = {"id": f"{side}-audio", "model": "matrix-audio", "created": at,
                 "usage": {"prompt_tokens": 30, "completion_tokens": 15,
                           "prompt_tokens_details": {"cached_tokens": 5, "audio_tokens": 3},
                           "completion_tokens_details": {"audio_tokens": 4, "accepted_prediction_tokens": 6,
                                                          "rejected_prediction_tokens": 2}}}
        add(local_file, audio, at, audio["model"], 25, 5, 15,
            **{"audio-input": 3, "audio-output": 4, "accepted-prediction": 6, "rejected-prediction": 2})
        at = start + 421
        gemini = {"id": f"{side}-tool", "model": "matrix-tool", "created": at,
                  "usageMetadata": {"promptTokenCount": 40, "cachedContentTokenCount": 4,
                                    "candidatesTokenCount": 8, "thoughtsTokenCount": 2,
                                    "toolUsePromptTokenCount": 9, "totalTokenCount": 59}}
        # 40 prompt (4 read) + 9 tool input + 8 candidate + 2 thoughts = 59.
        add(local_file, gemini, at, gemini["model"], 45, 4, 10, thinking=2, **{"tool-prompt": 9})
    # Deliberately inside the time window but outside the selected model filter.
    add(local_file, {"id": "noise", "model": "distractor", "created": START + 100, "input": 99, "output": 88},
        START + 100, "distractor", 99, None, 88)
    for folder, events in files.items():
        path = root / folder
        path.parent.mkdir(parents=True, exist_ok=True)
        with path.open("x", encoding="utf-8") as stream:
            for event in events:
                stream.write(json.dumps(event) + "\n")
    settings = root / ".agentmeter"
    settings.mkdir(exist_ok=True)
    (settings / "prices.json").write_text(json.dumps({
        PAID: [8, 2, 24, 10, 16, 0, 1, 1], FREE: [0, 0, 0, 0, 0, 0, 1, 1]}), encoding="utf-8")
    (settings / "finance.json").write_text(json.dumps({
        "schema": 1, "bills": [{"id": "bill", "month": "2025-01", "cents": 1234}],
        "plans": [{"id": "plan", "accounts": ["CC"], "monthlyCents": 2500}],
        "local": {"usdPerKWh": 0.20, "kWhByMonth": {"2025-01": 5}}}), encoding="utf-8")
    return sorted(ledger, key=lambda r: r["at"])


def rounded(value):
    return math.floor(value + 0.5)


def measurement(records, key):
    """Return a scalar and reporting count independently of AgentMeter."""
    if not records:
        return None, 0
    n = len(records)
    fresh = sum(r["input"] for r in records)
    reads = sum(r["cached"] or 0 for r in records)
    output = sum(r["output"] for r in records)
    inputs = [r["input"] + (r["cached"] or 0) for r in records]
    total = fresh + reads + output
    times = [r["at"] for r in records]
    minutes = Counter(t // 60 for t in times)
    volumes = Counter()
    for r, count in zip(records, inputs):
        volumes[r["at"] // 60] += count + r["output"]
    common = {
        "total": total, "input": fresh, "output": output, "uncached": fresh + output, "responses": n,
        "average-input": (fresh + reads) / n, "average-output": output / n,
        "average-uncached": (fresh + output) / n, "peak-input": max(inputs),
        "peak-output": max(r["output"] for r in records),
        "peak-uncached": max(r["input"] + r["output"] for r in records),
        "long-input": sum(v for v in inputs if v > 100_000), "long-prompts": sum(v > 100_000 for v in inputs),
        "active-minutes": len(minutes), "tokens-per-active-minute": total / len(minutes),
        "peak-minute": max(volumes.values()), "peak-records-minute": max(minutes.values()),
        "span-seconds": times[-1] - times[0], "output-share": 100 * output / total,
    }
    if key in common:
        return rounded(common[key]), n
    if key == "longest-gap":
        return (max(b-a for a, b in zip(times, times[1:])), n) if n > 1 else (None, 0)
    if key in OUTCOMES:
        stops = [r["stop"] for r in records if "stop" in r]
        return (stops.count(key), len(stops)) if stops else (None, 0)
    field = {"cache-rate": "cached", "cache-reads": "cached", "write-share": "write",
             "thinking-share": "thinking"}.get(key, key)
    reported = [r for r in records if r.get(field) is not None]
    if not reported:
        return None, 0
    values = [r[field] for r in reported]
    if key in ("decode-tps", "prefill-tps"):
        tokens, duration = zip(*values)
        value = 1000 * sum(tokens) / sum(duration)
    elif key in ("thinking-share", "write-share"):
        denominator = "output" if key == "thinking-share" else "input"
        value = 100 * sum(values) / sum(r[denominator] for r in reported)
    elif key == "cache-rate":
        value = 100 * reads / (fresh + reads)
    elif key == "cache-reads":
        value = sum(v > 0 for v in values)
    elif key.endswith("-ms") or key == "reported-tps":
        value = sum(values) / len(values)
    else:
        value = sum(values)
    return rounded(value), len(values)


def profile(binary, root):
    env = {**os.environ, "TZ": "UTC"}
    for key in ("AGENTMETER_TEST_HOME", "HOME", "CFFIXED_USER_HOME", "XDG_CONFIG_HOME", "XDG_DATA_HOME"):
        env[key] = str(root)
    for key in ("CODEX_HOME", "CLAUDE_CONFIG_DIR", "DISPLAY", "WAYLAND_DISPLAY"):
        env.pop(key, None)

    def call(*args):
        result = subprocess.run([binary, *args], env=env, cwd=root, stdin=subprocess.DEVNULL,
                                capture_output=True, timeout=35)
        assert CANARY.encode() not in result.stdout + result.stderr, "transcript found in command output"
        assert result.returncode == 0, (args, result.returncode, result.stderr[:240])
        text = result.stdout.decode("utf-8")
        return text if "--csv" in args else json.loads(text)

    status = call("index", "status", "--json")
    assert status.get("testProfile") is True and status.get("exists") is False, "expected a fresh test profile"
    return call


def window(records, start=START, end=END):
    return [r for r in records if start <= r["at"] < end and r["model"].startswith(PREFIX)]


def by(records, field):
    groups = defaultdict(list)
    for row in records:
        groups[field(row)].append(row)
    return groups


def number(text, decimal=False):
    """Accept localized digit grouping. Currency here always has a fractional part."""
    if text == "—":
        return None
    digits = re.sub(r"[^\d.,٫]", "", text)
    if decimal:
        parts = re.split(r"[.,٫]", digits)
        assert len(parts) > 1, text
        value = float("".join(parts[:-1]) + "." + parts[-1])
    else:
        value = int(re.sub(r"\D", "", digits))
    return -value if "-" in text or "−" in text else value


def check_display(text, value, unit, state="", change=False):
    assert text.endswith("*") == (state == "partial"), (text, value, state)
    if value is None:
        assert text == "—", text
        return
    if change:
        assert text.startswith("+") == (value > 0), text
    if unit == "%":
        assert text.rstrip("*").endswith(" pp" if change else "%")
    if unit == "microUSD":
        assert "$" in text and round(number(text, True) * 1_000_000) == value, (text, value)
    else:
        assert number(text) == value, (text, value)


def check_pair(metric, row, current, previous):
    pairs = []
    for part, records, field in [(row, current, "reading"), (row["previous"], previous, "earlier")]:
        value, known = measurement(records, metric)
        state = ("empty" if not records else "unknown" if value is None else
                 "partial" if known < len(records) else "observed")
        expected = (value, known, len(records), state, measurement(records, "total")[0])
        actual = tuple(part[k] for k in ("value", "known", "records", "state", "total"))
        assert actual == expected, (metric, row.get("key"), field, actual, expected)
        check_display(row[field], value, METRICS[metric], state)
        pairs.append(actual)
    a, b = pairs
    delta = a[0] - b[0] if a[3] == b[3] == "observed" else None
    assert row["delta"] == delta, (metric, delta)
    assert row["reporting"] == f"{a[1]} / {a[2]}"
    check_display(row["change"], delta, METRICS[metric], change=True)
    return a, b, delta


def check_exports(call, screen):
    controls = screen["workspace"]
    args = controls["replay"]["arguments"]
    assert args[0] == "analytics" and args[-1] == "--json" and "--labels" not in args
    assert args[args.index("--model") + 1] == PREFIX
    assert args[args.index("--metric") + 1] == screen["metric"]
    saved = json.loads(controls["json"])
    assert call(*args) == saved, ("CLI JSON replay", screen["metric"])
    exported = call(*args[:-1], "--csv")
    table = list(csv.DictReader(io.StringIO(exported)))
    assert table == list(csv.DictReader(io.StringIO(controls["csv"])))
    for secret in (PREFIX, "CC-board", "CX-work", "distractor", "worker", "workspace"):
        assert secret not in exported + controls["json"], ("identifier in masked export", secret)
    assert not saved["labels"] and not saved["truncated"]
    assert len(table) == len(saved["rows"]) == len(screen["rows"])
    assert len(saved["heatmap"]) == len(screen["heatmap"])
    for actual, public in [(screen["overall"], saved["overall"]), *zip(screen["heatmap"], saved["heatmap"]),
                           *zip(screen["rows"], saved["rows"])]:
        for key in ("value", "known", "records", "state", "total", "delta", "previous"):
            assert actual[key] == public[key], ("masked JSON", key)
    for entry, row in zip(table, saved["rows"]):
        assert entry["key"] == row["key"] and entry["metric"] == screen["metric"] and entry["by"] == "model"
        assert entry["unit"] == screen["unit"]
        assert tuple(int(entry[k]) for k in ("from", "until", "compareFrom", "compareUntil")) == (
            START, END, PREVIOUS, START)
        assert entry["delta"] == ("" if row["delta"] is None else str(row["delta"]))
        for prefix, side in [("", row), ("previous.", row["previous"])]:
            for key in ("value", "known", "records", "state", "total", "input", "cached", "output", "cacheKnown",
                        "firstAt", "lastAt", "activeMinutes", "longestGapSeconds", "spanSeconds", "peakMinute",
                        "peakMinuteAt", "pricedRecords"):
                assert entry[prefix + key] == ("" if side[key] is None else str(side[key])), ("CSV", prefix, key)
            amount = entry[prefix + "estimatedUSD"]
            assert (float(amount) if amount else None) == side["estimatedUSD"]
            for key in ("distributions", "observedOutput"):
                if key in side:
                    assert json.loads(entry[prefix + key]) == side[key]


PERIOD = ["--since", iso(START), "--until", iso(END)]
FILTERED = PERIOD + ["--model", PREFIX, "--by", "model"]


def matrix(call, ledger):
    current, prior = window(ledger), window(ledger, PREVIOUS, START)
    selected = by(current, lambda r: r["model"])
    earlier = by(prior, lambda r: r["model"])
    def clock(r):
        return dt.datetime.fromtimestamp(r["at"], dt.timezone.utc).hour

    now_cells, old_cells = by(current, clock), by(prior, clock)
    minutes = by(current, lambda r: r["at"] // 60 * 60)
    advertised = set(call("help", "--json")["query"]["metrics"])
    expected = set(METRICS) - {"span-seconds"}
    assert advertised == expected, ("changed query metric catalog", advertised ^ expected)
    summaries = {}
    for metric, unit in METRICS.items():
        options = FILTERED + ["--metric", metric, "--compare"]
        chart = call("analytics", "workspace", "--labels", "--json", "--timezone", "UTC", *options)
        controls = chart["workspace"]
        assert {r["id"] for r in controls["metrics"]} == set(METRICS), "changed desktop metric catalog"
        assert (chart["from"], chart["until"], chart["comparison"]["from"], chart["comparison"]["until"]) == (
            START, END, PREVIOUS, START)
        assert chart["unit"] == unit and chart["metric"] == metric and not chart["coverage"]["partial"]
        assert chart["matches"] == len(chart["rows"]) == len(selected)
        total = chart["overall"]
        overall = check_pair(metric, total, current, prior)
        assert [card["value"] for card in controls["cards"]] == [
            total["reading"], total["earlier"], total["change"], total["reporting"]]
        cells = {(cell["weekday"], cell["hour"]): cell for cell in chart["heatmap"]}
        assert set(cells) == {(2, hour) for hour in set(now_cells) | set(old_cells)}
        heatmap = {h: check_pair(metric, cell, now_cells[h], old_cells[h]) for (_, h), cell in cells.items()}
        model_rows = {row["key"]: row for row in chart["rows"]}
        assert model_rows.keys() == selected.keys()
        groups = {key: check_pair(metric, row, selected[key], earlier[key]) for key, row in model_rows.items()}
        timeline = {}
        if metric in advertised:
            canonical = call("query", *options, "--json")
            assert (canonical["from"], canonical["until"], canonical["metric"]) == (START, END, metric)
            assert [r["key"] for r in canonical["rows"]] == list(model_rows)
            for row in canonical["rows"]:
                a, b, change = groups[row["key"]]
                assert (row["value"], row["previous"], row.get("delta")) == (a[0], b[0], change), (metric, row)
                if "known" in row:
                    assert (row["known"], row["requests"], row["previousKnown"], row["previousRequests"]) == (
                        a[1], a[2], b[1], b[2]), (metric, row)
            bins = call("query", *PERIOD, "--model", PREFIX, "--by", "minute", "--metric", metric, "--json")
            for bucket in bins["rows"]:
                t = int(dt.datetime.strptime(bucket["key"], "%Y-%m-%d %H:%M %z").timestamp())
                assert t in minutes and t not in timeline, (metric, t)
                value, known = measurement(minutes[t], metric)
                assert bucket["value"] == value, ("minute", t, metric, value, bucket)
                if "known" in bucket:
                    assert (bucket["known"], bucket["requests"]) == (known, len(minutes[t])), (metric, t)
                timeline[t] = bucket["value"]
            assert timeline.keys() == minutes.keys(), ("incomplete timeline", metric)
        check_exports(call, chart)
        summaries[metric] = (overall, groups, heatmap, timeline)
    return summaries


TIMINGS = {"ttft-ms": "First token", "turn-ms": "Turn time", "total-ms": "Total time",
           "load-ms": "Model load", "prefill-ms": "Prefill time", "eval-ms": "Decode time",
           "queue-ms": "Queue time", "prefill-tps": "Prefill speed", "decode-tps": "Decode speed",
           "reported-tps": "Reported speed"}


def samples(records, name):
    if name == "inputWithReads":
        return [r["input"] + (r["cached"] or 0) for r in records]
    if name == "uncached":
        return [r["input"] + r["output"] for r in records]
    if name in ("decode-tps", "prefill-tps"):
        return [1000 * r[name][0] / r[name][1] for r in records if name in r]
    return [r[name] for r in records if name in r]


def rank(values, percentile):
    return sorted(values)[math.ceil(len(values) * percentile / 100) - 1]


def distributions(records, profile, labels=None):
    for key in ["inputWithReads", "output", "uncached", *TIMINGS]:
        values = list(map(rounded, samples(records, key)))
        if not values:
            assert key not in profile, ("invented distribution", key)
            continue
        row = profile[key]
        bounds = row["upperInclusive"]
        expected_unit = "tokens" if key not in TIMINGS else ("ms" if key.endswith("-ms") else "tok/s")
        assert row["unit"] == expected_unit
        assert bounds == sorted(set(bounds)) and row["samples"] == len(values)
        counts = [0] * (len(bounds) + 1)
        tokens = counts.copy()
        for value in values:
            index = bisect_left(bounds, value)
            counts[index] += 1
            tokens[index] += value
        assert row["counts"] == counts and (row["min"], row["max"]) == (min(values), max(values)), key
        if key not in TIMINGS:
            assert row["tokensByBin"] == tokens
        for p in (50, 90, 95, 99):
            i = bisect_left(bounds, rank(values, p))
            assert row[f"p{p}Bin"] == i
            if labels is not None and key in TIMINGS:
                expected = f"> {bounds[-1]}" if i == len(bounds) else f"{bounds[i-1]+1 if i else 0}–{bounds[i]}"
                shown = labels[TIMINGS[key]]
                assert (shown[f"p{p}"], shown["samples"], shown["unit"]) == (expected, str(len(values)), row["unit"])


def comparison(records):
    """Comparison values retain full precision and use different sample denominators."""
    n = len(records)
    fresh = sum(r["input"] for r in records)
    cached = sum(r["cached"] or 0 for r in records)
    reported = sum(r["cached"] is not None for r in records)
    cost, priced = measurement(records, "api-microusd")
    limited, stops = measurement(records, "limited")
    expected = {
        "records": (n, n),
        "freshPerRecord": (fresh / n, n),
        "outputPerRecord": (sum(r["output"] for r in records) / n, n),
        "cachePct": (100 * cached / (fresh + cached) if reported else None, reported),
        "usdPerPricedRecord": (cost / 1_000_000 / priced if priced else None, priced),
        "limitStopPct": (100 * limited / stops if stops else None, stops),
    }
    for key, field in [("ttft-ms", "firstTokenMs"), ("turn-ms", "turnMs")]:
        durations = samples(records, key)
        expected[field] = (sum(durations) / len(durations) if durations else None, len(durations))
    return expected


def model_reports(call, ledger):
    selected = window(ledger)
    groups = by(selected, lambda r: r["model"])
    models = call("query", *FILTERED, "--details", "--json")
    chart = call("analytics", "workspace", "--labels", "--json", "--timezone", "UTC", *FILTERED,
                 "--metric", "total", "--compare", "--details")
    check_exports(call, chart)
    labels = {r["name"]: r for r in chart["workspace"]["timings"]}
    assert set(labels) == set(TIMINGS.values())
    distributions(selected, chart["overall"]["distributions"], labels)
    first, last = (START + 59) // 60 * 60, END // 60 * 60
    activity = {r["key"]: r for r in chart["rows"]}
    aliases = {
        "responses": "records", "average-input": "avgInput", "average-output": "avgOutput",
        "average-uncached": "avgUncached", "peak-uncached": "peakUncached", "peak-input": "peakInput",
        "peak-output": "peakOutput", "long-prompts": "longPrompts", "long-input": "longInput",
        "active-minutes": "activeMinutes", "tokens-per-active-minute": "tokensPerActiveMinute",
        "peak-minute": "peakMinute", "peak-records-minute": "peakRecordsMinute", "longest-gap": "longestGapSeconds",
        "cache-reads": "cachedRecords", "cache-rate": "cachePct", "thinking-share": "thinkingSharePct",
        "write-share": "writeSharePct", "output-share": "outputSharePct", "api-microusd": "estimatedUSD",
    }
    assert {r["key"] for r in models["rows"]} == set(groups)
    for row in models["rows"]:
        key = row["key"]
        events = groups[key]
        assert row["distributions"] == activity[key]["distributions"]
        distributions(events, row["distributions"])
        assert row["firstAt"] == events[0]["at"] and row["lastAt"] == events[-1]["at"]
        assert row["lastAt"] - row["firstAt"] == activity[key]["spanSeconds"]
        assert row["cacheKnown"] == measurement(events, "cached")[1]
        assert row["pricedRecords"] == measurement(events, "api-microusd")[1]
        for metric, unit in METRICS.items():
            if metric == "span-seconds":
                continue
            field = aliases.get(metric, metric)
            value, known = measurement(events, metric)
            raw = row[field]
            if raw is not None and unit in ("%", "microUSD"):
                raw = rounded(raw * (1_000_000 if unit == "microUSD" else 1))
            if metric in ("cached", "cache-reads") and not known:
                # The detailed report retains the raw subtotal and a separate reporting count.
                value = 0
            assert raw == value, ("detailed model", key, metric, raw, value)
            if field + "Known" in row:
                assert row[field + "Known"] == known, (key, metric, known)
        assert row["observedOutput"] == activity[key]["observedOutput"]
        minutes = Counter()
        for event in events:
            if first <= event["at"] < last:
                minutes[event["at"] // 60 * 60] += event["output"]
        pace = row["observedOutput"]
        assert (pace["from"], pace["until"]) == (first, last)
        assert math.isclose(pace["averageTPS"], sum(minutes.values()) / (last - first))
        assert math.isclose(pace["lastMinuteTPS"], minutes[last - 60] / 60)
        assert math.isclose(pace["peakMinuteTPS"], max(minutes.values(), default=0) / 60)
        if minutes:
            assert pace["peakAt"] == max(minutes, key=minutes.get)

    mixed = call("analytics", *PERIOD, "--by", "session", "--metric", "cached", "--labels", "--json")
    session = next(r for r in mixed["rows"] if r["key"] == "CX-work")
    assert (session["value"], session["known"], session["records"], session["state"]) == (0, 1, 3, "partial")
    for left, right in [(PAID, FREE), (FREE, LOCAL), (STUDIO, GAP)]:
        pair = call("query", *FILTERED, "--left", left, "--right", right, "--json")
        assert (pair["from"], pair["until"], pair["left"], pair["right"]) == (START, END, left, right)
        a, b = comparison(groups[left]), comparison(groups[right])
        assert pair["metrics"].keys() == a.keys()
        for key, values in pair["metrics"].items():
            x, y = a[key][0], b[key][0]
            assert (values["leftSamples"], values["rightSamples"]) == (a[key][1], b[key][1])
            delta = None if x is None or y is None else x - y
            for field, expected in (("left", x), ("right", y), ("delta", delta)):
                actual = values[field]
                assert actual == expected or (actual is not None and expected is not None
                                              and math.isclose(actual, expected)), (left, right, key, field)
    return chart["overall"]["distributions"]


def laboratory(call, ledger):
    result = call("lab", *PERIOD, "--details", "--limit", "100", "--json")
    assert (result["from"], result["until"], result["binSeconds"]) == (START, END, 19)
    assert result["invalid"] == 0 and not result["partial"]
    rows = {r["model"]: r for r in result["rows"]}
    assert set(rows[LOCAL]["metrics"]) | set(rows[STUDIO]["metrics"]) | set(rows[SERVED]["metrics"]) == {
        item["key"] for item in result["guide"]}
    timeline_keys = ("decode-tps", "prefill-tps", "reported-tps", "ttft-ms", "queue-ms", "load-ms")
    output = {}
    for model in [LOCAL, STUDIO, SERVED]:
        row = rows[model]
        records = [e for e in window(ledger) if e["model"] == model]
        assert row["completed"] == row["requests"] == len(records) and row["failures"] == 0
        assert model in row["selectionTitle"] and row["selectionKey"]
        for key, value in row["metrics"].items():
            meta = {"concurrency": 1, "queue-depth": 0, "energy-wh": 0.5}
            values = [meta[key]] * len(records) if key in meta else samples(records, key)
            assert value["samples"] == len(values)
            for p in (25, 50, 75, 90, 95, 99):
                assert math.isclose(value[f"p{p}"], rank(values, p)), (model, key, p)
            if key in ("decode-tps", "prefill-tps"):
                assert value["weightedTPS"] == measurement(records, key)[0]
                assert value["timedTokens"] == sum(e[key][0] for e in records)
                assert value["durationMS"] == sum(e[key][1] for e in records)
        for key, field in [("decode-tps", "weightedDecodeTPS"), ("prefill-tps", "weightedPrefillTPS"),
                           ("reported-tps", "meanReportedTPS")]:
            assert row[field] == measurement(records, key)[0]
        buckets = by(records, lambda e: START + (e["at"] - START) // 19 * 19)
        assert [b["from"] for b in row["timeline"]] == sorted(buckets)
        for point in row["timeline"]:
            events = buckets[point["from"]]
            assert point["completed"] == len(events)
            for key in timeline_keys:
                assert (point.get(key), point.get(key + "Known", 0)) == measurement(events, key)
        output[model] = {"timeline": row["timeline"], "metrics": row["metrics"]}
    return output


def finance(call, ledger):
    options = ["finance", "--month", "2025-01", "--by", "model", "--json"]
    report = call(*options)
    panel = call(*options, "--panel")
    overall = report["overall"]
    expected = measurement(ledger, "api-microusd")
    # The closed month includes both time-boundary sentinels and the unrelated model.
    assert report["from"] <= ledger[0]["at"] < ledger[-1]["at"] < report["until"]
    assert (round(overall["estimatedUSD"] * 1_000_000), overall["pricedRecords"]) == expected
    assert overall["total"] == measurement(ledger, "total")[0]
    assert overall["records"] == len(ledger) == overall["pricedRecords"] + overall["unpricedRecords"] + overall["localRecords"]
    assert overall["localRecords"] == sum(r["local"] for r in ledger)
    assert overall["unpricedRecords"] == 4
    assert math.isclose(sum(overall[k] for k in ("inputUSD", "cachedUSD", "outputUSD", "writeUSD")),
                        overall["estimatedUSD"])
    summary = call("query", "--since", iso(report["from"]), "--until", iso(report["until"]),
                   "--details", "--json")["overall"]
    for field in ("input", "cached", "output", "total", "records", "pricedRecords", "estimatedUSD"):
        assert summary[field] == overall[field], ("monthly summary", field)
    assert report["observed"]["billedUSD"] == 12.34 and report["subscriptions"]["monthlyUSD"] == 25
    assert report["local"]["minimumOperatingUSD"] == 1 and report["local"]["operatingUSD"] is None
    amounts = [number(card["value"], True) for card in panel["cards"]]
    assert amounts == [overall["estimatedUSD"], 12.34, 25, 1], (amounts, overall["estimatedUSD"])
    assert panel["cards"][3]["value"].startswith("≥") and panel["cards"][0]["note"] == "25 priced"
    for label, key in [("records", "records"), ("local", "localRecords"), ("unpriced", "unpricedRecords")]:
        assert f"{overall[key]} {label}" in panel["coverage"]
    shown = {row["title"]: row for row in panel["sections"][0]["rows"]}
    groups = by(ledger, lambda r: r["model"])
    assert shown.keys() == groups.keys() and len(report["rows"]) == len(groups)
    for row in report["rows"]:
        key = row["key"]
        micro, priced = measurement(groups[key], "api-microusd")
        assert row["total"] == measurement(groups[key], "total")[0]
        assert row["pricedRecords"] == priced
        assert row["estimatedUSD"] == number(shown[key]["value"], True) == (
            micro / 1_000_000 if micro is not None else None)
        assert f'{priced} of {len(groups[key])} priced' in shown[key]["note"]
    return {field: overall[field] for field in ("total", "records", "pricedRecords", "unpricedRecords", "localRecords",
                                                "estimatedUSD", "inputUSD", "outputUSD", "cachedUSD", "writeUSD")}


def incidents(call, ledger):
    options = ["incidents", "--at", str(END-1), "--details", "--json"]
    report = call(*options, "--display")
    display = report.pop("display")
    assert report == call(*options)
    assert (report["from"], report["until"], report["replay"]) == (START, END, True)
    assert display["heading"].startswith(f'{report["active"]} active · {report["assessed"]} checks')
    by_id = {row["id"]: row for row in display["rows"]}
    paid = [r for r in window(ledger) if r["model"] == PAID]
    raw = sum(r["input"] + r["cached"] for r in paid)
    expected = {
        "cache-drop": (100 * sum(r["cached"] for r in paid) / raw, 90, 10, 4, "%"),
        "cost-spike": (measurement(paid, "api-microusd")[0] / 1_000_000, 0.07944, 10, 4, "$"),
        "token-spike": (measurement(paid, "uncached")[0], 3060, 10, 4, "tokens"),
        "decode-slowdown": (25, 100, 10, 10, "tok/s"),
        "repeated-blocks": (3, None, 9, 0, "responses"),
        "repeated-failures": (3, None, 9, 0, "responses"),
    }
    assert {r["rule"] for r in report["rows"]} == set(expected)
    assert report["matches"] == report["active"] == len(by_id) == len(expected)
    evidence = {}
    for row in report["rows"]:
        rule = row["rule"]
        observed, previous, n, earlier, unit = expected[rule]
        card = by_id[row["id"]]
        assert (row["samples"], row["baselineSamples"]) == (n, earlier)
        assert card["samples"].startswith(str(n) + " ") and row["confidence"] in card["samples"].lower()
        assert not card["operation"] and not card["button"], "replay must be read-only"
        if earlier:
            assert f"· {earlier} earlier" in card["samples"]
        for key, value in [("observed", observed), ("baseline", previous)]:
            if value is None:
                assert row[key] is None and card[key] == "—"
                continue
            assert math.isclose(row[key], value) and unit in card[key], (rule, key)
            decimal = unit == "$" or (unit == "%" and not float(value).is_integer())
            assert number(card[key], decimal) == round(value, 2), (rule, key, card[key])
        scale = max(observed, previous or 0)
        assert math.isclose(card["currentFraction"], observed / scale)
        if previous is not None:
            assert math.isclose(card["previousFraction"], previous / scale)
        evidence[rule] = [round(row["observed"], 8), None if not earlier else round(row["baseline"], 8), n, earlier]
    return evidence


def verify(binary):
    with tempfile.TemporaryDirectory(prefix="agentmeter measurements ") as directory:
        root = Path(directory).resolve()
        (root / ".agentmeter-test").touch()
        call = profile(binary, root)
        ledger = seed(root)
        batch = call("index", "update", "--budget-ms", "30000", "--json")
        assert batch["testProfile"] and not batch["partial"] and batch["events"] == len(ledger) == 60
        assert call("index", "update", "--json")["events"] == 0
        # Independent strict totals, derived by hand in docs/audit-usage.md.
        # Assert the two periods before relying on the per-metric calculator.
        for records, expected in [(window(ledger), (28, 254_005, 139, 378, 23, 254_522)),
                                  (window(ledger, PREVIOUS, START), (21, 3_380, 27_089, 238, 16, 30_707))]:
            fresh = sum(row["input"] for row in records)
            hits = sum(row["cached"] or 0 for row in records)
            output = sum(row["output"] for row in records)
            observed = sum(row["cached"] is not None for row in records)
            assert (len(records), fresh, hits, output, observed, fresh + hits + output) == expected
            assert measurement(records, "total") == (expected[-1], expected[0])
        result = {"metrics": matrix(call, ledger), "profiles": model_reports(call, ledger),
                  "lab": laboratory(call, ledger), "finance": finance(call, ledger),
                  "incidents": incidents(call, ledger)}
        print(f"PASS {binary.name} | {len(METRICS)} metrics | 8 models | 6 incidents | lab and finance")
        return result


def canonical(value):
    """JSON encoders may spell the same whole-number measurement as 25 or 25.0."""
    if isinstance(value, dict):
        return {str(k): canonical(v) for k, v in value.items()}
    if isinstance(value, (list, tuple)):
        return list(map(canonical, value))
    if isinstance(value, float) and value.is_integer():
        return int(value)
    return value


def main():
    if not __debug__:
        raise SystemExit("Run without Python optimization so assertions are active.")
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("hosts", type=Path, nargs="+", help="one or more AgentMeter CLI executables")
    parser.add_argument("--expect-digest", help="compare with a previously printed measurement digest")
    args = parser.parse_args()
    reference = verify(args.hosts[0].resolve(strict=True))
    for host in args.hosts[1:]:
        other = verify(host.resolve(strict=True))
        for section in reference:
            assert other[section] == reference[section], ("CLI hosts disagree", section)
    encoded = json.dumps(canonical(reference), sort_keys=True, separators=(",", ":"), allow_nan=False).encode()
    digest = hashlib.sha256(encoded).hexdigest()
    print(f"measurement-sha256 {digest}")
    if args.expect_digest and digest != args.expect_digest:
        raise SystemExit("Measurement digest differs from the supplied reference.")


if __name__ == "__main__":
    main()
