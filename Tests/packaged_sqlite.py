"""Verify the packaged Swift reader with a disposable Antigravity SQLite source."""
from contextlib import closing
import json
import os
from pathlib import Path
import sqlite3
import subprocess
import sys
import tempfile
import time


def varint(n):
    return bytes([n]) if n < 128 else bytes([128 | (n & 127)]) + varint(n >> 7)


def blob(field, data):
    return varint(field * 8 + 2) + varint(len(data)) + data


def metadata(model):
    # Five fresh, three output and ten cached tokens, linked to step 1.
    usage = bytes([16, 5, 24, 3, 40, 10])
    return blob(1, blob(4, usage) + blob(19, model)) + blob(2, b"\x01")


def check(binary):
    with tempfile.TemporaryDirectory(prefix="AgentMeter SQLite ") as name:
        root = Path(name).resolve()
        (root / ".agentmeter-test").touch()
        env = {k: v for k, v in os.environ.items()
               if not k.startswith("AGENTMETER_") and k not in {"CODEX_HOME", "CLAUDE_CONFIG_DIR"}}
        env.update(HOME=str(root), CFFIXED_USER_HOME=str(root), XDG_DATA_HOME=str(root),
                   XDG_CONFIG_HOME=str(root), AGENTMETER_TEST_HOME=str(root))

        def call(*args):
            reply = subprocess.run([binary, *args, "--json"], cwd=root, env=env, check=True,
                                   capture_output=True, stdin=subprocess.DEVNULL, timeout=30)
            return json.loads(reply.stdout)

        status = call("index", "status")
        if status.get("testProfile") is not True or status.get("exists") is not False:
            raise RuntimeError("Expected an empty disposable profile before importing")

        def update(expected):
            result = call("index", "update", "--budget-ms", "10000")
            assert result["events"] == expected and not result["partial"], result

        def counts(account, expected):
            usage = call("query", "--since", "all", "--account", account, "--details")["overall"]
            assert (usage["records"], usage["total"], usage["cached"]) == (expected, 18 * expected, 10 * expected)

        source = root / ".gemini/antigravity-cli/conversations/11111111-2222-3333-4444-555555555555.db"
        source.parent.mkdir(parents=True)
        with closing(sqlite3.connect(source)) as db:
            if db.execute("PRAGMA journal_mode=WAL").fetchone()[0] != "wal":
                raise RuntimeError("The Antigravity fixture requires SQLite WAL support")
            db.executescript("""
                CREATE TABLE gen_metadata(idx INTEGER PRIMARY KEY, data BLOB);
                CREATE TABLE steps(idx INTEGER PRIMARY KEY, metadata BLOB);
                INSERT INTO gen_metadata VALUES(1,X'00');
            """)
            db.execute("INSERT INTO steps VALUES(1,?)", (blob(1, b"\x08" + varint(int(time.time()) - 15)),))
            db.execute("INSERT INTO gen_metadata VALUES(2,?)", (metadata(b"gemini-test"),))
            db.commit()
            version = db.execute("PRAGMA data_version").fetchone()
            update(1)
            counts("AGG", 1)
            db.execute("INSERT INTO gen_metadata VALUES(3,?)", (metadata(b"claude-test"),))
            update(0)  # An uncommitted provider row is invisible to the reader.
            db.commit()
            update(1)
            counts("AGC", 1)
            assert db.execute("PRAGMA data_version").fetchone() == version

        # The checkpointed source also works without its WAL companions.
        before = source.read_bytes()
        update(0)
        assert source.read_bytes() == before
        source.rename(source.with_suffix(".offline"))
        counts("AGG", 1)
        counts("AGC", 1)
        assert call("index", "verify")["integrity"] == "ok"
        print("PASS", binary.name, "Antigravity SQLite, WAL visibility, cursor replay and offline history")


if __name__ == "__main__":
    if len(sys.argv) < 2:
        sys.exit("Usage: python3 Tests/packaged_sqlite.py CLI [CLI ...]")
    for candidate in sys.argv[1:]:
        check(Path(candidate).resolve(strict=True))
