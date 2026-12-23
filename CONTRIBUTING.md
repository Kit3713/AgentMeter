# Contributing

Use a recent Swift toolchain on macOS. Run `bash test.sh` and `bash build.sh` before submitting a change. The tests use synthetic events and do not require any provider sign-in.

Keep the CLI snapshot contract in src/Shared.swift small. Parser changes should include a synthetic regression case for duplicate events, cache accounting and unavailable fields. Preserve read-only provider access and keep provider polling out of the CLI query path.

Please include your macOS, CLI and AgentMeter versions in bug reports. Use synthetic examples. Never attach raw transcripts, local databases, account settings, personal snapshots or credentials.
