# Windows observer development

**Regular app file access remains unobserved.** These development probes stay outside the shipping targets. They neither request elevation nor run a machine-wide trace. They never open actual AI profiles, act on a monitored program, publish incidents or grant Fleet permissions.

## Windows user-space tests for 0.9.5

Run `python -I -B -S Observers/Windows/ScopedReadTest.py` on Windows. Add `--with-engine` in a checkout with Swift to test the scoped read through the shared rule. The runner takes no user paths or target PIDs. It creates and removes its own disposable files. `--controls` runs the portable decision and record-parsing checks without starting a helper.

### One cooperative reader

[ScopedReadTest.py](ScopedReadTest.py) gives one child a read-only handle to a 37-byte test object and four unnamed synchronization events. The parent retains the process handles and checks the PID, running state and full [creation FILETIME](https://learn.microsoft.com/en-us/windows/win32/api/processthreadsapi/nf-processthreadsapi-getprocesstimes) at both ends of a window under eight seconds. A missing grant, timeout, changed lifetime or unavailable observation cannot produce a positive signal.

[Inherited file handles](https://learn.microsoft.com/en-us/windows/win32/procthread/inheritance) refer to one object. The parent measures its [file position](https://learn.microsoft.com/en-us/windows/win32/api/fileapi/nf-fileapi-setfilepointerex) independently of the child's read result. It also samples the child's [process I/O counters](https://learn.microsoft.com/en-us/windows/win32/api/winnt/ns-winnt-io_counters). A positive fixture requires all three conditions in the same interval.

- The position advances from 0 to 37.
- The read operation count increases by exactly one.
- The read transfer count increases by exactly 37 bytes.

Only the cooperative fixture guarantees one serialized operation on the known object. Aggregate I/O can include other devices, a cursor can move independently of a read, and mapped or asynchronous operations may behave differently. The [Swift handoff](FixtureSignal.swift) maps this **invented file category** to `environmentRead` under partial coverage in the test only. A production observer cannot infer that category, intent, a physical disk read or a transfer from process totals.

### Directory change evidence

[ConfigNotice.py](ConfigNotice.py) arms one asynchronous, nonrecursive [ReadDirectoryChangesW](https://learn.microsoft.com/en-us/windows/win32/api/winbase/nf-winbase-readdirectorychangesw) operation on a dedicated temporary directory. The caller supplies an authorized, already open handle. The probe refuses reparse points and never reads file contents. Only exact UTF-16 `.mcp.json` matches in the single 4 KiB [notification batch](https://learn.microsoft.com/en-us/windows/win32/api/winnt/ns-winnt-file_notify_information) count. It discards names and returns a categorical result. No PID or read signal comes from this API.

`configNotice` means the watched name appeared in a name, size or last-write notification. `noMatch` describes only that batch. Missing consent or unsupported access is unavailable. A timeout, overflow, malformed batch or failed completion is partial. The runner drains a [cancelled operation](https://learn.microsoft.com/en-us/windows/win32/api/ioapiset/nf-ioapiset-cancelioex) before releasing its buffer. The wait limit excludes cancellation cleanup. No watch survives the call. The probe cannot prove a semantic change, identify an actor, distinguish an alias, or cover intervals between calls.

### Evidence and limits

On January 1, 2027 UTC, three consecutive runs under the existing Windows user on build 10.0.26300 with Python 3.13.17 produced three positive read witnesses. The nine idle, EOF and seek-only controls yielded no positive witness. All three seek-only cases reported partial. The timed read windows were 0.06, 0.06 and 0.08 ms, excluding helper startup, cleanup and any UI work. These are fixture observations only.

All nine create, rewrite and removal trials produced a configuration notice. Three neighboring `.mcp.json.bak` trials produced no match and three silent windows returned partial. Synthetic controls also cover changed birth, missing permission and malformed notifications. The Swift adapter passed separately on macOS using synthetic identities. The Windows CI invocation with `--with-engine` exercises both layers together. No general detection rate, live device survey, current user exposure assessment or production overhead follows from these tests.

## Offline ETW reducer

The isolated C11 reducer accepts only in-memory synthetic records. It has no trace controller, file reader, process lookup, privilege request, persistent storage or network interface.

Each fixture models explicit consent for at most 60 seconds and a single independently verified process-tree root with one retained issuing thread. The authorized, initial and final PID and birth must agree. Birth is the original Windows process creation identifier, kept as an opaque 64-bit integer. The input also requires verified thread lifetime, an observation epoch and known loss counters. These are fixture assertions. A real owner-side collector would have to establish them independently.

### Evidence

The decoder accepts only the documented classic [FileIo v2](https://learn.microsoft.com/windows/win32/etw/fileio) GUID and 64-bit little-endian fields. It checks both the issuing header and the payload thread identifier. A matching [Create](https://learn.microsoft.com/windows/win32/etw/fileio-create) and successful [OperationEnd](https://learn.microsoft.com/windows/win32/etw/fileio-opend) establish an open object. A [Read](https://learn.microsoft.com/windows/win32/etw/fileio-readwrite) must use that object. Its own matching operation end must have status zero and actual bytes in the range 1 through the requested size. The completing context may differ. [Cleanup or close](https://learn.microsoft.com/windows/win32/etw/fileio-simpleop) retires the object.

Only the latest positive witness per category survives, in completion order. Each contains `at` in Unix seconds, `pid`, `birth` and `signal`. The transient UTF-16 name is checked once during open. A direct child of a directory named `.ssh` yields `sshRead`. An exact `.env` basename elsewhere yields `environmentRead`. These labels describe path categories. They establish no file contents, key material, subsequent use or transfer. No name, object pointer, request ID, command or byte count leaves the reducer.

### Gaps

Only a complete fixture can report zero witnesses. Missing consent, changed identity and unsupported schemas are unavailable. Lost [events or buffers](https://learn.microsoft.com/windows/win32/api/evntrace/ns-evntrace-event_trace_properties), sequence gaps, unknown loss accounting, ambiguous pairs and capacity limits discard the batch with distinct reason flags. A lost close can make an old object identifier misleading. No state crosses batches.

The fixture supports 512 records, 32 simultaneous open objects and one outstanding operation. Earlier opens, mapped reads, concurrent requests, renames, aliases, other path forms and other signal classes have no coverage. Sequence numbers are assigned by the fixture before delivery. They are not a guarantee supplied by ETW. Windows provider layouts and loss accounting still need independent native validation before any production integration.

### Synthetic check

Run in an isolated build directory with the three source files. No traces or actual test documents are involved.

~~~sh
cc -std=c11 -Wall -Wextra -Werror ReadEvidence.c TestReadEvidence.c -o fixture
./fixture
~~~

For a Windows developer prompt, compile with `cl /std:c11 /W4 /WX ReadEvidence.c TestReadEvidence.c /Fe:fixture.exe`, then run `fixture.exe`.
