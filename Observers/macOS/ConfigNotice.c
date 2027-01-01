// Standalone, unprivileged vnode delivery check. All descriptors refer to
// disposable files in a private directory. No profile paths are accepted.
#include <dispatch/dispatch.h>
#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <unistd.h>

static int witness(int fd, int folder, int replace) {
    dispatch_queue_t queue = dispatch_queue_create("agentmeter.fixture", DISPATCH_QUEUE_SERIAL);
    dispatch_semaphore_t ready = dispatch_semaphore_create(0);
    dispatch_semaphore_t seen = dispatch_semaphore_create(0);
    dispatch_semaphore_t stopped = dispatch_semaphore_create(0);
    unsigned long mask = replace ? (DISPATCH_VNODE_DELETE | DISPATCH_VNODE_RENAME) : DISPATCH_VNODE_WRITE;
    dispatch_source_t watch = dispatch_source_create(DISPATCH_SOURCE_TYPE_VNODE, fd, mask, queue);
    if (!watch) { close(fd); return 0; }
    dispatch_source_set_registration_handler(watch, ^{ dispatch_semaphore_signal(ready); });
    dispatch_source_set_event_handler(watch, ^{
        if (dispatch_source_get_data(watch) & mask) dispatch_semaphore_signal(seen);
    });
    dispatch_source_set_cancel_handler(watch, ^{ close(fd); dispatch_semaphore_signal(stopped); });
    dispatch_activate(watch);
    int ok = !dispatch_semaphore_wait(ready, dispatch_time(DISPATCH_TIME_NOW, 3*NSEC_PER_SEC));
    int other = openat(folder,".mcp.json.bak",O_WRONLY|O_CREAT|O_TRUNC|O_NOFOLLOW,0600);
    if (other < 0 || write(other,"{}",2) != 2) ok = 0;
    if (other >= 0) close(other);
    // An unrelated write must not be credited to the watched object.
    if (!dispatch_semaphore_wait(seen, dispatch_time(DISPATCH_TIME_NOW, 100*NSEC_PER_MSEC))) ok = 0;
    if (ok && replace) {
        ok = !renameat(folder,".mcp.json.bak",folder,".mcp.json");
    } else if (ok) {
        int writer = openat(folder,".mcp.json",O_WRONLY|O_NOFOLLOW);
        ok = writer >= 0 && write(writer,"{}",2) == 2;
        if (writer >= 0) close(writer);
    }
    if (ok) ok = !dispatch_semaphore_wait(seen, dispatch_time(DISPATCH_TIME_NOW, 3*NSEC_PER_SEC));
    dispatch_source_cancel(watch);
    if (dispatch_semaphore_wait(stopped, dispatch_time(DISPATCH_TIME_NOW, 3*NSEC_PER_SEC))) return 0;
    dispatch_release(watch);
    dispatch_release(queue);
    dispatch_release(ready);
    dispatch_release(seen);
    dispatch_release(stopped);
    return ok;
}

int main(void) {
    char dir[] = "/private/tmp/agentmeter-vnode.XXXXXXXX";
    if (!mkdtemp(dir)) return 1;
    int folder = open(dir,O_RDONLY|O_DIRECTORY|O_NOFOLLOW);
    if (folder < 0) { rmdir(dir); return 1; }
    int create = openat(folder,".mcp.json",O_WRONLY|O_CREAT|O_EXCL,0600);
    int ok = create >= 0;
    if (ok) close(create);
    for (int replace=0;ok && replace<2;++replace) {
        int fd = openat(folder,".mcp.json",O_EVTONLY|O_CLOEXEC|O_NOFOLLOW);
        ok = fd >= 0 && witness(fd,folder,replace);
    }
    unlinkat(folder,".mcp.json.bak",0);
    unlinkat(folder,".mcp.json",0);
    close(folder);
    if (rmdir(dir) || !ok) return 1;
    puts("PASS macOS vnode fixture write and replacement, unrelated neighbor controls");
    return 0;
}
