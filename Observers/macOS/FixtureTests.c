// No ES client or OS sample. Every number and path here is synthetic.
#include "Fixture.h"
#include <assert.h>
#include <stdio.h>

static const AMTestProcess root = {42,1800000000123456ULL};
static const uint64_t start = 1800000010987654ULL;

static void send_write(AMFixture *s, uint64_t seq, AMTestProcess actor, bool same,
                       uint64_t stamp, const char *path) {
    if (am_fixture_header(s,3,true,true) && am_fixture_accept(s,seq,actor,same,stamp))
        am_fixture_write(s,stamp,path,strlen(path));
}

int main(void) {
    assert(am_fixture_micros(1800000000,123456) == root.birth);
    assert(!am_fixture_micros(1,-1) && !am_fixture_micros(1,1000000));
    assert(!am_fixture_micros(INT64_MAX,1));
    assert(!am_fixture_valid((AMTestProcess){1,1},start));
    assert(!am_fixture_valid((AMTestProcess){42,0},start));
    assert(!am_fixture_valid(root,root.birth-1));
    AMFixture invalid = {.target=root,.start=start};
    assert(!am_fixture_header(&invalid,2,true,true)); // no birth
    assert(!am_fixture_header(&invalid,3,false,true)); // authorization
    assert(!am_fixture_header(&invalid,4,true,false)); // open or any non-write
    assert(am_fixture_finish(&invalid,true,true,true).partial && !invalid.report.count);
    AMFixture window = {.target=root,.start=start};
    const char *names[] = {"startupChange","hostsChange","agentPermissionChange","mcpChange"};
    for (unsigned i = 0; i < AMCanaryCount; ++i) {
        send_write(&window,i,root,true,start+i*1000000,am_canaries[i].path);
        AMTestEvent event = window.report.rows[i];
        assert(event.at == 1800000010 + i && !strcmp(event.signal,names[i]));
        assert(event.birth == root.birth && event.pid == root.pid);
    }
    assert(window.report.count == 4 && !window.report.partial && !window.report.dropped);
    assert(!am_fixture_finish(&window,false,true,true).count);
    assert(!am_fixture_finish(&window,true,true,false).count);
    assert(!am_fixture_finish(&window,true,true,true).partial);
    assert(am_fixture_finish(&window,true,false,true).partial);

    AMFixture check = {.target=root,.start=start};
    const char *path = am_canaries[1].path;
    send_write(&check,0,(AMTestProcess){43,root.birth},true,start,path);
    send_write(&check,1,(AMTestProcess){42,root.birth+1},true,start,path);
    send_write(&check,2,root,false,start,path);
    send_write(&check,3,root,true,start-1,path);
    send_write(&check,4,root,true,start+5000000,path);
    send_write(&check,5,root,true,start,"/private/tmp/AgentMeter-ES-Fixture/hosts.test.extra");
    send_write(&check,6,root,true,start,"/private/tmp/Other/hosts.test");
    assert(check.report.partial && !check.report.count && !check.report.dropped);
    send_write(&check,9,root,true,start+4999999,path);
    send_write(&check,9,root,true,start,path);
    send_write(&check,8,root,true,start,path);
    assert(check.report.count == 1 && check.report.dropped == 2);

    AMFixture burst = {.target=root,.start=start};
    for (unsigned i = 0; i <= AMEventLimit; ++i) send_write(&burst,i,root,true,start,path);
    assert(burst.report.partial && burst.report.limited && burst.report.count == AMEventLimit);
    AMFixture ignored = {.target=root,.start=start};
    for (unsigned i = 0; i <= AMMessageLimit; ++i) send_write(&ignored,i,root,false,start,path);
    assert(ignored.report.partial && ignored.report.limited && !ignored.report.count);
    puts("PASS synthetic macOS write notifications, lifetime, bounds and sequence gaps");
}
