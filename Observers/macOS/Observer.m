#import "Observer.h"
#import <EndpointSecurity/EndpointSecurity.h>
#import <Foundation/Foundation.h>
#include <bsm/libbsm.h>
#include <time.h>

static uint64_t micros(struct timespec t) {
    return t.tv_nsec >= 0 && t.tv_nsec < 1000000000 ? am_fixture_micros(t.tv_sec,t.tv_nsec/1000) : 0;
}

static bool selectFixture(es_client_t *client, audit_token_t token) {
    // Invert process and target filters before subscribing. Leave Apple's
    // default executable-path muting intact. Never fall back to a broad feed.
    if (es_mute_process(client,&token) != ES_RETURN_SUCCESS) return false;
    for (size_t i = 0; i < AMCanaryCount; ++i) {
        if (es_mute_path(client,am_canaries[i].path,ES_MUTE_PATH_TYPE_TARGET_LITERAL) != ES_RETURN_SUCCESS)
            return false;
    }
    return es_invert_muting(client,ES_MUTE_INVERSION_TYPE_PROCESS) == ES_RETURN_SUCCESS &&
           es_muting_inverted(client,ES_MUTE_INVERSION_TYPE_PROCESS) == ES_MUTE_INVERTED &&
           es_invert_muting(client,ES_MUTE_INVERSION_TYPE_TARGET_PATH) == ES_RETURN_SUCCESS &&
           es_muting_inverted(client,ES_MUTE_INVERSION_TYPE_TARGET_PATH) == ES_MUTE_INVERTED;
}

static void receive(AMFixture *s, audit_token_t token, const es_message_t *m) {
    if (!am_fixture_header(s,m->version,m->action_type == ES_ACTION_TYPE_NOTIFY,
                           m->event_type == ES_EVENT_TYPE_NOTIFY_WRITE)) return;
    const es_process_t *actor = m->process;
    struct timeval born = actor->start_time;
    AMTestProcess p = {audit_token_to_pid(actor->audit_token),am_fixture_micros(born.tv_sec,born.tv_usec)};
    uint64_t stamp = micros(m->time);
    bool sameToken = memcmp(&actor->audit_token,&token,sizeof token) == 0;
    if (!am_fixture_accept(s,m->seq_num,p,sameToken,stamp)) return;
    const es_file_t *file = m->event.write.target;
    if (file->path_truncated || !S_ISREG(file->stat.st_mode) || file->stat.st_nlink != 1 ||
        file->stat.st_uid != audit_token_to_euid(token)) {
        s->report.partial = true;
        return;
    }
    am_fixture_write(s,stamp,file->path.data,file->path.length);
}

AMFixtureReport am_es_observe_fixture(AMTestProcess test, audit_token_t token) {
    AMFixtureReport unavailable = {.partial = true};
    struct timespec now;
    if (clock_gettime(CLOCK_REALTIME,&now) || !am_fixture_valid(test,micros(now)) ||
        audit_token_to_pid(token) != test.pid ||
        !audit_token_to_euid(token) || audit_token_to_euid(token) != audit_token_to_ruid(token))
        return unavailable;
    NSObject *lock = [NSObject new];
    dispatch_semaphore_t stop = dispatch_semaphore_create(0);
    __block AMFixture fixture = {.target = test};
    __block bool closed = false;
    es_client_t *client = NULL;
    es_new_client_result_t result = es_new_client(&client, ^(es_client_t *unused, const es_message_t *m) {
        (void)unused;
        @synchronized(lock) {
            if (closed) return;
            receive(&fixture,token,m);
            if (fixture.report.limited) {
                closed = true;
                dispatch_semaphore_signal(stop);
            }
        }
    });
    if (result != ES_NEW_CLIENT_RESULT_SUCCESS || !client) return unavailable;
    const es_event_type_t event = ES_EVENT_TYPE_NOTIFY_WRITE;
    bool configured = selectFixture(client,token);
    if (configured && !clock_gettime(CLOCK_REALTIME,&now)) fixture.start = micros(now);
    bool subscribed = am_fixture_valid(test,fixture.start) &&
                      es_subscribe(client,&event,1) == ES_RETURN_SUCCESS;
    bool drained = false;
    if (subscribed) {
        dispatch_semaphore_wait(stop,dispatch_time(DISPATCH_TIME_NOW,AMWindow * NSEC_PER_SEC));
        bool ended = es_unsubscribe_all(client) == ES_RETURN_SUCCESS;
#if __MAC_OS_X_VERSION_MAX_ALLOWED >= 270000
        if (__builtin_available(macOS 27.0,*)) {
            dispatch_semaphore_t done = dispatch_semaphore_create(0);
            if (ended && es_sync_client(client,^{ dispatch_semaphore_signal(done); }) == ES_RETURN_SUCCESS)
                drained = dispatch_semaphore_wait(done,dispatch_time(DISPATCH_TIME_NOW,500*NSEC_PER_MSEC)) == 0;
        }
#else
        (void)ended;
#endif
    }
    bool deleted = es_delete_client(client) == ES_RETURN_SUCCESS;
    @synchronized(lock) {
        closed = true;
        return am_fixture_finish(&fixture,subscribed,drained,deleted);
    }
}
