# Windows file-read observer prototype

**Live coverage is unavailable.** This isolated C11 reducer accepts only in-memory synthetic records. It has no trace controller, file reader, process lookup, privilege request, persistent storage or network interface. It is outside the shipping targets.

Each fixture models explicit consent for at most 60 seconds and a single independently verified process-tree root with one retained issuing thread. The authorized, initial and final PID and birth must agree. Birth is the original Windows process creation identifier, kept as an opaque 64-bit integer. The input also requires verified thread lifetime, an observation epoch and known loss counters. These are fixture assertions. A real owner-side collector would have to establish them independently.

## Evidence

The decoder accepts only the documented classic [FileIo v2](https://learn.microsoft.com/windows/win32/etw/fileio) GUID and 64-bit little-endian fields. It checks both the issuing header and the payload thread identifier. A matching [Create](https://learn.microsoft.com/windows/win32/etw/fileio-create) and successful [OperationEnd](https://learn.microsoft.com/windows/win32/etw/fileio-opend) establish an open object. A [Read](https://learn.microsoft.com/windows/win32/etw/fileio-readwrite) must use that object. Its own matching operation end must have status zero and actual bytes in the range 1 through the requested size. The completing context may differ. [Cleanup or close](https://learn.microsoft.com/windows/win32/etw/fileio-simpleop) retires the object.

Only the latest positive witness per category survives, in completion order. Each contains `at` in Unix seconds, `pid`, `birth` and `signal`. The transient UTF-16 name is checked once during open. A direct child of a directory named `.ssh` yields `sshRead`. An exact `.env` basename elsewhere yields `environmentRead`. These labels describe path categories. They establish no file contents, key material, subsequent use or transfer. No name, object pointer, request ID, command or byte count leaves the reducer.

## Gaps

Only a complete fixture can report zero witnesses. Missing consent, changed identity and unsupported schemas are unavailable. Lost [events or buffers](https://learn.microsoft.com/windows/win32/api/evntrace/ns-evntrace-event_trace_properties), sequence gaps, unknown loss accounting, ambiguous pairs and capacity limits discard the batch with distinct reason flags. A lost close can make an old object identifier misleading. No state crosses batches.

The fixture supports 512 records, 32 simultaneous open objects and one outstanding operation. Earlier opens, mapped reads, concurrent requests, renames, aliases, other path forms and other signal classes have no coverage. Sequence numbers are assigned by the fixture before delivery. They are not a guarantee supplied by ETW. Windows provider layouts and loss accounting still need independent native validation before any production integration.

## Synthetic check

Run in an isolated build directory with the three source files. No traces or actual test documents are involved.

~~~sh
cc -std=c11 -Wall -Wextra -Werror ReadEvidence.c TestReadEvidence.c -o fixture
./fixture
~~~

For a Windows developer prompt, compile with `cl /std:c11 /W4 /WX ReadEvidence.c TestReadEvidence.c /Fe:fixture.exe`, then run `fixture.exe`.
