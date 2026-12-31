# Archive measurement and write audit

[Archive.save](../src/Archive.swift) commits log positions, first-seen usage and additional evidence in one transaction. A failed cursor insert rolls back the accompanying usage. A retry can then commit both. A repeated response keeps its original token charge. A conflicting helper link becomes ambiguous once and stays ambiguous on replay. See [usage accounting](audit-usage.md) for source boundaries.

## What changed in 0.9.3

SQLite's [REPLACE](https://www.sqlite.org/lang_conflict.html) deletes a conflicting cursor row and inserts a new one. The archive now uses a [conditional UPSERT](https://www.sqlite.org/lang_upsert.html) to update the position in place. Equal positions cause no row change. A rotated log can move backwards, and zero can replace an unknown position. Existing rows keep their identity. No migration is required.

A full indexing pass compares the connection's [total change count](https://www.sqlite.org/c3ref/total_changes.html) before and after the cursor batch. A changed cursor, newly inserted response or changed coverage state can advance `lastIndexed`. Repeating a completed pass with identical cursors and unchanged coverage leaves the timestamp and archive generation alone. Other work, including retention, a saved continuation or a paired machine sample, can still cause writes. A sample by itself cannot prove complete usage coverage.

Machine history now skips a payload if its observation time differs from the indexed timestamp. Quota history additionally requires the window length to match the indexed minutes. For example, a five-hour reading stored under a seven-day key cannot supply either window. These checks preserve the original database. Local, managed and headless reads share them on an updated reporter. Older reporters retain their own behavior.

## Reproduce the measurements

Run `swift test --filter IndexArchiveTests` to exercise the [disposable archive tests](../Tests/Portable/IndexArchiveTests.swift). They replay 120 cursors, move one, rewind it, repair a null position, simulate a failing insert, repeat conflicting helper evidence and mix matching and misplaced observations.

A separate in-memory comparison counted 4,096-byte pages whose serialized contents differed between successive commits. Each batch changes 21 positions and immediately replays those same positions. Both strategies produced identical final key/value rows and passed SQLite integrity checks.

| Synthetic logs | Changed batches, REPLACE | Changed batches, UPSERT | Identical repeats, REPLACE | Identical repeats, UPSERT |
|---:|---:|---:|---:|---:|
| 20 | 202 | 70 | 107 | 0 |
| 2,000 | 523 | 126 | 396 | 0 |

These are page differences summed over 18 rounds with Python 3.14.5 and SQLite 3.54.1. Layout and counts may vary by version. The experiment excludes other tables, journaling, checkpoints and the filesystem. It cannot measure physical bytes written, energy or SSD wear. See [storage overhead](audit-storage.md#collection-cost-fleet-and-reproduction).

```python
import hashlib, random, sqlite3

replace = "INSERT OR REPLACE INTO cursors VALUES(?,?)"
upsert = """INSERT INTO cursors(key,pos) VALUES(?,?)
            ON CONFLICT(key) DO UPDATE SET pos=excluded.pos
            WHERE cursors.pos IS NOT excluded.pos"""

def keys(i):
    tag = hashlib.sha256(f"project{i}".encode()).hexdigest()
    return [f"{kind}:{tag}/activity-{tag}.jsonl"
            for kind in ("j1", "check", "mtime", "identity", "owner")]

def trial(n, sql):
    db = sqlite3.connect(":memory:")
    db.execute("PRAGMA page_size=4096")
    db.execute("PRAGMA temp_store=MEMORY")
    db.execute("CREATE TABLE cursors(key TEXT PRIMARY KEY,pos INTEGER)")
    db.executemany(replace, ((k, 1000000+i) for i in range(n) for k in keys(i)))
    db.commit()
    before = db.serialize()
    rng = random.Random(1440)
    active = rng.sample(range(n), min(31, n))
    totals = [0, 0]
    for i in range(18):
        batch = [(k, 2500000+20*i+j) for j, f in enumerate(rng.sample(active, 7))
                 for k in keys(f)[:3]]
        for phase in (0, 1):
            db.executemany(sql, batch)
            db.commit()
            after = db.serialize()
            totals[phase] += sum(before[p:p+4096] != after[p:p+4096]
                                 for p in range(0, max(len(before), len(after)), 4096))
            before = after
    assert db.execute("PRAGMA integrity_check").fetchone() == ("ok",)
    rows = db.execute("SELECT key,pos FROM cursors ORDER BY key").fetchall()
    db.close()
    return totals, rows

for count in (20, 2000):
    old, a = trial(count, replace)
    new, b = trial(count, upsert)
    assert a == b
    print(count, old, new)
```
