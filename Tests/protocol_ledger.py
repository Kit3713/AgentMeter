"""Independent CLI check of provider partitions, timing and dated invoices.

Uses Python 3.10+, a marked temporary home and synthetic API ledger. No server,
provider or hardware queries. Expected values are specified before importing.
"""
import argparse
from collections import Counter, defaultdict
from datetime import datetime, timezone
from decimal import Decimal as D, ROUND_HALF_UP, getcontext
import json
import os
from pathlib import Path
import subprocess
import tempfile

getcontext().prec = 50
START = 1748779200  # 2025-06-01 12:00 UTC
PRICE = [2, 0.5, 4, 3, 8, 0, 1, 1]
GROUPS = (1, 3, 7, 9, 13, 15, 21, 31, 41, 51, 81, 103, 125, 157, 207, 255, 501, 777,
          999, 1001, 1225, 1701, 2327, 2801, 3001, 4001, 5001)
TOLERANCE = {"tokens": 0, "records": 0, "calls": 0, "microUSD": 0, "USD": D("5e-10"),
             "tokens/s": D("0.5"), "percentage points": D("0.005")}


def iso(t):
    return datetime.fromtimestamp(t, timezone.utc).isoformat().replace("+00:00", "Z")


def create(root):
    events, ledger, prices = [], {}, {}

    def add(name, raw, fresh, reads, output, *, write=None, long=0, thoughts=None, calls=None,
            prefill=None, decode=None, assumed=False, priced=True, rate=PRICE):
        # The expected numbers come from the request specification, never
        # by looking at the imported rows, a rate table or the C calculator.
        events.append(dict(id=name, model=name, created=START, **raw))
        prices[name] = rate
        hits = reads or 0
        writes = write or 0
        unit, read, out, short, extended = (D(str(n)) for n in rate[:5])
        micro = ((fresh - writes) * unit + hits * read + output * out
                 + (writes - long) * short + long * extended) if priced else None
        ledger[name] = {
            "records": 1, "total": fresh + hits + output, "input": fresh, "cached": hits, "output": output,
            "cacheKnown": int(reads is not None), "thinking": thoughts, "thinkingKnown": int(thoughts is not None),
            "write": write, "writeKnown": int(write is not None),
            "cachePct": D(100 * hits) / (fresh + hits) if reads is not None and fresh + hits else None,
            "tool-calls": calls, "tool-callsKnown": int(calls is not None),
            "prefill-tps": prefill, "decode-tps": decode,
            "prefill-tpsKnown": int(prefill is not None), "decode-tpsKnown": int(decode is not None),
            "estimatedUSD": micro / 1_000_000 if priced else None,
            "rank": micro.to_integral_value(rounding=ROUND_HALF_UP) if priced else None,
            "pricedRecords": int(priced), "assumedRecords": int(assumed),
        }

    # Exact half-microdollar examples and deliberately distinct nearby prices.
    for n in range(1, 140, 2):
        add(f"half-{n}", {"usage": {"prompt_tokens": n, "completion_tokens": 0}},
            n, None, 0, rate=[0.5, 0, 0, 0, 0, 0, 1, 1])
    for model, price in [("under", 7.4999), ("over", 7.5001)]:
        add(model, {"usage": {"prompt_tokens": 1, "completion_tokens": 0}},
            1, None, 0, rate=[price, 0, 0, 0, 0, 0, 1, 1])

    split = [{"ttl": "1h", "inputTokens": 15}, {"ttl": "5m", "inputTokens": 5}]
    bed = dict(inputTokens=50, outputTokens=10, totalTokens=60, cacheReadInputTokens=10)
    add("bed-all", {"usage": dict(bed, cacheDetails=split, cacheWriteInputTokens=20)},
        40, 10, 10, write=20, long=15)
    add("bed-exclusive", {"usage": dict(bed, inputTokens=20, cacheDetails=split)},
        40, 10, 10, write=20, long=15)
    add("bed-one", {"usage": dict(bed, cacheDetails=split[:1], cacheWriteInputTokens=15)},
        40, 10, 10, write=15, long=15)
    add("bed-conflict", {"usage": dict(bed, cacheDetails=split, cacheWriteInputTokens=19)},
        40, 10, 10, write=19, priced=False)
    add("bed-missing", {"usage": dict(bed, cacheWriteInputTokens=20)}, 40, 10, 10, write=20, assumed=True)
    add("bed-empty", {"usage": dict(bed, cacheDetails=[])}, 40, 10, 10, write=0)

    claude = dict(input_tokens=3, output_tokens=8, cache_creation_input_tokens=None,
                  cache_creation=dict(ephemeral_5m_input_tokens=10, ephemeral_1h_input_tokens=3))
    add("claude-null", {"usage": claude}, 16, None, 8, write=13, long=3)
    chat = dict(prompt_tokens=30, completion_tokens=6)
    timing = dict(prompt_n=20, cache_n=10, prompt_ms=0.625, predicted_n=6, predicted_ms=1.5)
    add("fraction", {"usage": chat, "timings": timing}, 20, 10, 6, prefill=32_000, decode=4_000)
    add("zero", {"usage": chat, "timings": dict(timing, prompt_ms=0, predicted_ms=0)}, 20, 10, 6)
    for key, extra in [("multiple", {"n": 2}), ("failure", {"status": "failed"})]:
        add(key, {"usage": chat, "timings": timing, **extra}, 20, 10, 6)
    add("invalid", {"usage": dict(chat, prompt_tokens_details={"cached_tokens": 55}), "timings": timing},
        30, None, 6, decode=4_000, priced=False)
    add("conflicting", {"usage": dict(chat, prompt_tokens_details={"cached_tokens": 10},
                                      input_tokens_details={"cached_tokens": 15})},
        30, None, 6, priced=False)
    add("aliases", {"usage": dict(chat, cached_input_tokens=10, reasoning_output_tokens=3,
                                  completion_tokens_details={"reasoning_tokens": 3})},
        20, 10, 6, thoughts=3)
    add("reason-conflict", {"usage": dict(chat, reasoning_output_tokens=2,
                                          completion_tokens_details={"reasoning_tokens": 3})},
        30, None, 6)
    add("tools", {"usage": chat, "output": [
        {"type": "function_call", "call_id": "a"}, {"type": "function_call", "call_id": "a"},
        {"type": "function_call_output", "call_id": "a"}, {"type": "file_search_call", "id": "b"}]},
        30, None, 6, calls=2)
    add("tools-zero", {"usage": chat, "choices": [{"message": {"tool_calls": []}}]},
        30, None, 6, calls=0)

    # A Gemini tool result is additional input. Thought tokens are part of output.
    add("gemini", {"usageMetadata": dict(promptTokenCount=40, cachedContentTokenCount=4,
                                        toolUsePromptTokenCount=9, candidatesTokenCount=8,
                                        thoughtsTokenCount=2, totalTokenCount=59)},
        45, 4, 10, thoughts=2)
    # Date-selected price changes depend on the event clock, including after
    # reopening the archive. Two events are deliberately unpriced.
    prices["dated"] = PRICE
    revisions = [
        dict(id="new", effective=START+120, rates={"dated": [7, 0, 0, 0, 0, 0, 1, 1]}),
        dict(id="unavailable", effective=START+240, unpriced=["dated"]),
        dict(id="normal", effective=START+360, reset=["dated"]),
    ]
    boundaries = [(119, 2), (120, 7), (239, 7), (240, None), (359, None), (360, 2)]
    for offset, _ in boundaries:
        events.append(dict(id=f"rate-{offset}", created=START+offset, model="dated",
                           usage=dict(prompt_tokens=1000, completion_tokens=0)))
    base = root / ".agentmeter"
    feed = base / "feeds" / "example"
    feed.mkdir(parents=True)
    for count in GROUPS:
        prices[f"group-{count}"] = [0.5, 0, 0, 0, 0, 0, 1, 1]
    (base / "prices.json").write_text(json.dumps(prices), encoding="utf-8")
    (base / "price-history.json").write_text(json.dumps(dict(schema=1, revisions=revisions)), encoding="utf-8")
    # Every ID occurs twice. Partial streams carry plausible running totals
    # but cannot own a distinct completed observation.
    stream = dict(model="incomplete", id="stream", created=START, object="chat.completion.chunk",
                  choices=[{"delta": {}, "finish_reason": None}], usage=chat)
    with (feed / "prices.jsonl").open("x", encoding="utf-8") as handle:
        for event in [stream, *events, *events]:
            print(json.dumps(event), file=handle)
    return ledger, boundaries


def check(exe):
    maxima, errors = defaultdict(D), Counter()

    def measure(unit, value, reference):
        if value is None or reference is None:
            errors["availability"] += int(value != reference)
            return
        delta = abs(D(value) - D(reference))
        maxima[unit] = max(maxima[unit], delta)
        errors[unit] += int(delta > TOLERANCE[unit])

    with tempfile.TemporaryDirectory(prefix="meter-protocol-ledger-") as tmp:
        root = Path(tmp).resolve()
        (root / ".agentmeter-test").touch()
        env = {k: v for k, v in os.environ.items() if not k.startswith(("AGENTMETER_", "CODEX_", "CLAUDE_"))}
        env.update(HOME=str(root), CFFIXED_USER_HOME=str(root), XDG_DATA_HOME=str(root), XDG_CONFIG_HOME=str(root),
                   AGENTMETER_TEST_HOME=str(root), CLAUDE_CONFIG_DIR=str(root/".claude"),
                   CODEX_HOME=str(root/".codex"), TZ="UTC")

        def call(*args):
            result = subprocess.run([exe, *args, "--json"], cwd=root, env=env, capture_output=True,
                                    stdin=subprocess.DEVNULL, timeout=30, check=True)
            return json.loads(result.stdout, parse_float=D)

        status = call("index", "status")
        if not status.get("testProfile") or status.get("exists"):
            raise RuntimeError("Requires a fresh isolated profile")
        ledger, boundaries = create(root)
        size = len(ledger) + len(boundaries)
        measure("records", call("index", "update")["events"], size)
        measure("records", call("index", "update")["events"], 0)
        query = ["query", "--since", iso(START), "--until", iso(START+60), "--by", "model", "--limit", "200"]
        details = call(*query, "--details")
        data = {r["key"]: r for r in details["rows"]}
        ranks = {r["key"]: r["value"] for r in call(*query, "--metric", "api-microusd")["rows"]}
        errors["models"] += len(set(data) ^ set(ledger))
        for key, reference in ledger.items():
            if key not in data:
                continue
            row = data[key]
            for field, target in reference.items():
                unit = "tokens"
                if field == "cachePct":
                    unit = "percentage points"
                elif field == "estimatedUSD":
                    unit = "USD"
                elif field == "rank":
                    unit = "microUSD"
                elif field == "tool-calls":
                    unit = "calls"
                elif field.endswith("Known") or field.lower().endswith("records"):
                    unit = "records"
                elif field.endswith("-tps"):
                    unit = "tokens/s"
                measure(unit, ranks.get(key) if field == "rank" else row[field], target)

        for offset, price in boundaries:
            minute = call("query", "--since", iso(START+offset), "--until", iso(START+offset+1),
                          "--by", "model", "--details")
            measure("records", minute["overall"]["records"], 1)
            measure("USD", minute["overall"]["estimatedUSD"], None if price is None else D(price)/1000)
        total = sum(r["total"] for r in ledger.values()) + 1000 * len(boundaries)
        estimate = sum(r["estimatedUSD"] or 0 for r in ledger.values()) + D("0.018")
        month = call("finance", "--month", "2025-06")["overall"]
        measure("tokens", month["total"], total)
        measure("USD", month["estimatedUSD"], estimate)
        measure("records", month["records"], size)
        measure("records", month["pricedRecords"], sum(r["pricedRecords"] for r in ledger.values()) + 4)
        # The fixture is historical. It must not appear in the latest minute.
        measure("records", len(call("tps")["rows"]), 0)
        print(f"{size} distinct responses, {total} tokens, expected USD {estimate}, "
              f"measured {month['total']} tokens, USD {month['estimatedUSD']}")
        # A second import stresses addition. All components are below one
        # microdollar. Rounding each response would double the aggregate.
        path = root / ".agentmeter" / "feeds" / "example" / "groups.jsonl"
        with path.open("x", encoding="utf-8") as fp:
            for n in GROUPS:
                for j in range(n):
                    print(json.dumps(dict(id=f"group-{n}-{j}", model=f"group-{n}", created=START+3600,
                                          usage=dict(prompt_tokens=1, completion_tokens=0))), file=fp)
        measure("records", call("index", "update")["events"], sum(GROUPS))
        grouped = call("query", "--since", iso(START+3600), "--until", iso(START+3660),
                       "--by", "model", "--limit", "100", "--metric", "api-microusd")
        actual = {r["key"]: r["value"] for r in grouped["rows"]}
        wrong = 0
        for n in GROUPS:
            expected = (n + 1) // 2
            value = actual.get(f"group-{n}")
            measure("microUSD", value, expected)
            wrong += int(value != expected)
        print(f"{sum(GROUPS)} extra one-token responses, {wrong} of {len(GROUPS)} half ties missed")
    for unit in TOLERANCE:
        print(f"{unit}: max absolute error {maxima[unit]:.8g}, outside tolerance {errors[unit]}")
    if sum(errors.values()):
        raise SystemExit(f"Mismatches {dict(errors)}")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("binary", type=Path)
    check(parser.parse_args().binary.resolve(strict=True))
