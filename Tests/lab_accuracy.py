"""Independent decimal checks of the public Model Lab CLI using disposable JSONL."""
import argparse
import json
import os
from decimal import Decimal as D, ROUND_HALF_UP
from pathlib import Path
import subprocess
import tempfile
import time


def variable_timings():
    for i in range(137):
        # Nonuniform whole nanoseconds on both sides of half-millisecond
        # boundaries. Missing durations must remove the matching tokens.
        yield i + 1, (None if i % 11 == 0 else 1 + (7919*i + 53) % 1_500_001)


def records(now):
    # Distinct groups expose each sample, so a median cannot hide a large error.
    for i in range(1, 9):
        delay = i / 8
        yield dict(model_instance_id=f"delay-{i}", response_id=f"delay-{i}", created=now-70,
                   stats=dict(input_tokens=21, total_output_tokens=3, tokens_per_second=18.625,
                              time_to_first_token_seconds=delay/1000, model_load_time_seconds=delay/1000),
                   agentmeter=dict(queue_ms=delay), duration_ms=delay)

    for i, (ns, tokens) in enumerate([(400_000, 1), (600_000, 2)]):
        yield dict(id=f"engine-{i}", model="engine", done=True, created=now-100-i,
                   prompt_eval_count=50, prompt_eval_cached_count=30, eval_count=tokens,
                   eval_duration=ns, prompt_eval_duration=500_000 + 125_000*i,
                   load_duration=375_000, total_duration=1_625_000)
    for output, ns in variable_timings():
        sample = dict(id=f"rank-{output}", model="ranks", done=True, created=now-111,
                      prompt_eval_count=4, prompt_eval_cached_count=0, eval_count=output)
        if ns is not None:
            sample["eval_duration"] = ns
        yield sample

    yield dict(id="single", model="server", created=now-130,
               usage=dict(prompt_tokens=12, completion_tokens=21),
               metrics=dict(generation_time_ms=200, mean_itl_ms=10, queue_time_ms=12.375,
                            time_to_first_token_ms=80.125, time_to_first_content_token_ms=160.5,
                            tokens_per_second=74.625))
    yield dict(id="multi", model="server", created=now-131, n=2,
               usage=dict(prompt_tokens=12, completion_tokens=21),
               metrics=dict(generation_time_ms=7, mean_itl_ms=0.35, queue_time_ms=8,
                            time_to_first_token_ms=3, tokens_per_second=2100))
    # Stream envelopes can carry batch metadata absent from the final payload.
    yield dict(type="response.completed", prompt=[[1, 2], [3, 4]],
               response=dict(id="two-prompts", model="batch", created=now-132,
                             usage=dict(input_tokens=4, output_tokens=6),
                             metrics=dict(generation_time_ms=10, mean_itl_ms=2, queue_time_ms=8,
                                          time_to_first_token_ms=3, tokens_per_second=200)))

    # Some exporters attach cumulative counters to every phase notification.
    result = dict(model_instance_id="stream", response_id="completed", created=now-90,
                  stats=dict(input_tokens=6, total_output_tokens=3, tokens_per_second=12.5))
    for i, progress in enumerate([0.0, 0.5, 1.0]):
        yield dict(result, type="prompt_processing.progress", progress=progress, response_id=f"progress-{i}")
    yield dict(type="chat.end", result=result)
    yield dict(type="chat.end", result=result)

    for version, elapsed, age in [("1.0", 200.49, 400), ("2.0", 249.51, 200)]:
        for i in range(8):
            attributes = dict(runtime="vllm", platform="linux", state="warm", concurrency=1,
                              queue_depth=0, host_id="1234567890abcdef", runtime_version=version,
                              model_revision="stable", context_tokens=4096, quantization="Q4")
            yield dict(id=f"match-{version}-{i}", model="matched", created=now-age-i, agentmeter=attributes,
                       usage=dict(prompt_tokens=20, completion_tokens=10),
                       metrics=dict(time_to_first_token_ms=elapsed, generation_time_ms=90,
                                    queue_time_ms=2, mean_itl_ms=10))
            # Exactly +25% and −20% expressed with decimal counters. A
            # zero baseline queue cannot support a relative comparison.
            older = version == "1.0"
            phase = 33 if older else 41.25
            yield dict(id=f"border-{version}-{i}", model="border", created=now-age-i, agentmeter=attributes,
                       usage=dict(prompt_tokens=20, completion_tokens=11),
                       metrics=dict(time_to_first_token_ms=200.008 if older else 250.010,
                                    generation_time_ms=phase, queue_time_ms=0 if older else 60,
                                    mean_itl_ms=phase/10))
    for i, (output, wh) in enumerate([(100, 0.01), (900, 0.04), (10, 0.01), (100, None)]):
        meta = dict(runtime="vllm", event="failed" if i == 2 else "request")
        if wh is not None:
            meta["request_energy_wh"] = wh
        yield dict(id=f"request-{i}", created=now-100, model="energy", agentmeter=meta,
                   usage=dict(prompt_tokens=20, completion_tokens=output))
    for i, status in enumerate(("completed", "incomplete", "aborted", "completed", "completed")):
        usage = dict(prompt_tokens=10, completion_tokens=0 if i == 0 else 120)
        meta = dict(runtime="vllm", request_energy_wh=0.01)
        if i == 3:
            del usage["completion_tokens"]  # Rejected at ingestion. No inferred zero.
        if i == 4:
            meta = dict(runtime="vllm", device_power_w=100, host_wh=0.5)
        yield dict(id=f"edge-{i}", created=now-110, model="missing-output", agentmeter=meta,
                   usage=usage, status=status)
    for i, (output, wh, age) in enumerate([(100, 0.01, 200), (100, 0.02, 100)]):
        meta = dict(runtime="vllm", platform="linux", state="warm", concurrency=1,
                    queue_depth=0, host_id="1234567890abcdef", runtime_version=f"{i+1}.0",
                    model_revision="stable", context_tokens=4096, quantization="Q4", request_energy_wh=wh)
        yield dict(id=f"eff-{i}", model="eff-match", created=now-age, agentmeter=meta,
                   usage=dict(prompt_tokens=20, completion_tokens=output))


def audit(binary, costs=False):
    with tempfile.TemporaryDirectory(prefix="agentmeter-lab-oracle-") as temp:
        root = Path(temp).resolve()
        env = dict(os.environ, HOME=str(root), CFFIXED_USER_HOME=str(root), AGENTMETER_TEST_HOME=str(root),
                   XDG_CONFIG_HOME=str(root), XDG_DATA_HOME=str(root), TZ="UTC")
        for key in ("CODEX_HOME", "CLAUDE_CONFIG_DIR"):
            env.pop(key, None)
        (root / ".agentmeter-test").touch()

        def query(*args):
            reply = subprocess.run([binary, *args, "--json"], env=env, stdin=subprocess.DEVNULL,
                                   capture_output=True, check=True, timeout=35)
            return json.loads(reply.stdout, parse_float=D)

        if query("index", "status").get("testProfile") is not True:
            raise RuntimeError("The CLI did not confirm the disposable test profile.")
        (root / "local").mkdir(exist_ok=True)
        now = int(time.time())
        batch = records(now)
        if costs:
            batch = [
                dict(id="local", model="mixed", done=True, created=now, eval_count=10,
                     prompt_eval_count=50, prompt_eval_cached_count=30, agentmeter=dict(request_energy_wh=0.5)),
                dict(id="unknown", model="unknown", created=now, input=40, cached=4, output=6),
                dict(id="forwarded", model="mixed", done=True, created=now, eval_count=99,
                     prompt_eval_count=200_000, prompt_eval_cached_count=40_000, remote_model="remote"),
            ]
        lines = (json.dumps(row) + "\n" for row in batch)
        (root / "local" / "measurements.jsonl").write_text("".join(lines), encoding="utf-8")
        query("index", "update", "--budget-ms", "30000")
        replay = query("index", "update")
        assert replay["bytes"] == 0 and replay["events"] == 0
        if costs:
            saved = query("savings", "--cached")["periods"][-1]
            calendar = query("savings", "--cached", "--calendar")["periods"][-1]
            assert saved["total"] == calendar["total"]
            bill = query("finance")
            overall, local = bill["overall"], bill["local"]
            assert overall["records"] == 3 and overall["total"] == 200_209
            assert local["recordedWh"] == D("0.5")
            assert all(scenario["pricedRecords"] == local["records"] for scenario in local["alternatives"])
            return dict(comparisonTokens=saved["total"], longPrompts=saved["longPrompts"],
                        comparisonRecords=saved["records"], localFinanceTokens=local["tokens"],
                        localFinanceRecords=local["records"], energyObservations=local["energyObservations"],
                        unpricedRecords=overall["unpricedRecords"])
        summary = query("lab", "--since", "1h", "--details", "--limit", "100")
        groups = {row["model"]: row for row in summary["rows"]}
        errors = []
        for i in range(1, 9):
            target = D(i) / 8
            fields = groups[f"delay-{i}"]["metrics"]
            for key in ("ttft-ms", "queue-ms", "load-ms", "total-ms"):
                errors.append(abs(D(fields[key]["p50"])-target))
        request = groups["server"]
        direct = request["metrics"]["decode-tps"]
        assert request["multipleStreams"] == 1 and direct["samples"] == 1
        assert direct["timedTokens"] == 20 and direct["weightedTPS"] == (21-1)*1000//200
        assert request["metrics"]["overall-tps"]["p50"] == D("74.625")
        assert request["metrics"]["inter-token-ms"]["p50"] == D("10")
        aggregate = groups["engine"]
        assert aggregate["weightedDecodeTPS"] == D(3)*10**9/D(400_000+600_000)
        exact = D(2*(50-30))*10**9/D(500_000+625_000)
        assert aggregate["weightedPrefillTPS"] == exact.to_integral_value(rounding=ROUND_HALF_UP)
        values = [(count, ns) for count, ns in variable_timings() if ns is not None]
        timed = sum(count for count, _ in values)
        nanos = sum(ns for _, ns in values)
        speeds = sorted(D(count)*10**9/D(ns) for count, ns in values)
        measured = groups["ranks"]["metrics"]["decode-tps"]
        assert groups["ranks"]["completed"] == 137 and measured["samples"] == len(values)
        assert measured["timedTokens"] == timed
        assert abs(D(measured["durationMS"])*10**6-nanos) < D("0.0001")
        assert measured["weightedTPS"] == (D(timed)*10**9/nanos).to_integral_value(rounding=ROUND_HALF_UP)
        rank_errors = []
        for p in (25, 50, 75, 90, 95, 99):
            target = speeds[(p*len(values)+99)//100-1]
            rank_errors.append(abs(D(measured[f"p{p}"])-target)/target)
        assert max(rank_errors) < D("1e-14")
        def compare(model):
            comparison = query("lab", "compare", "--runtime", "vllm", "--model", model,
                               "--before", "1.0", "--after", "2.0", "--since", "1h")
            return comparison["rows"][0]

        metrics = compare("matched")["metrics"]["ttft-ms"]
        edge = compare("border")["metrics"]
        efficiency = groups["energy"].get("efficiency")
        matched = compare("eff-match").get("efficiency")
        assert abs(groups["energy"]["energyWh"]-D("0.06")) < D("1e-15")
        if efficiency:
            assert efficiency["eligible"] == 2 and efficiency["requests"] == 4
            assert efficiency["outputTokens"] == 1000 and efficiency["failures"] == 1
            assert abs(efficiency["eligibleWh"]-D("0.05")) < D("1e-15") and efficiency["joules"] == 180
            assert abs(efficiency["tokensPerJoule"]-D(1000)/180) < D("1e-14")
            assert abs(matched["before"]["tokensPerJoule"]-D(100)/36) < D("1e-14")
            assert abs(matched["after"]["tokensPerJoule"]-D(100)/72) < D("1e-14")
            output = groups["missing-output"]["efficiency"]
            assert output["requests"] == 4 and output["failures"] == 1 and output["eligible"] == 1
            assert output["outputTokens"] == 0 and output["tokensPerJoule"] == 0
            assert abs(output["eligibleWh"]-D("0.01")) < D("1e-15")
        assert D("250.010") / D("200.008") == D("1.25")
        assert D("33") / D("41.25") == D("0.8")
        return dict(measurements=len(errors), absoluteErrors=sum(e != 0 for e in errors),
                    outputPerJoule=efficiency["value"] if efficiency else None,
                    matchedPerJoule=matched["value"] if matched else None,
                    meanAbsoluteMs=float(sum(errors)/len(errors)), maximumAbsoluteMs=float(max(errors)),
                    timedRankSamples=len(values), rankTokens=timed, rankNanos=nanos,
                    rankWeightedTPS=measured["weightedTPS"], maxRelativeRankError=float(max(rank_errors)),
                    streamCompletions=groups["stream"]["completed"], timingAssessment=metrics["state"],
                    exactLatencyThreshold=edge["ttft-ms"]["state"], exactRateThreshold=edge["decode-tps"]["state"],
                    zeroComparison=edge["queue-ms"]["state"],
                    ambiguousSpeedSamples=groups["batch"]["metrics"].get("decode-tps", {}).get("samples", 0),
                    beforeMs=float(metrics["before"]["p50"]), afterMs=float(metrics["after"]["p50"]),
                    ollamaLoadMs=float(aggregate["metrics"]["load-ms"]["p50"]),
                    ollamaTotalMs=float(aggregate["metrics"]["total-ms"]["p50"]),
                    vllmQueueMs=float(request["metrics"]["queue-ms"]["p50"]),
                    weightedPrefill=float(aggregate["weightedPrefillTPS"]),
                    prefillRoundingError=float(abs(D(aggregate["weightedPrefillTPS"])-exact)))


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("binary", type=Path)
    parser.add_argument("--baseline", action="store_true", help="Print errors from the earlier build.")
    args = parser.parse_args()
    result = audit(str(args.binary.resolve(strict=True)))
    result.update(audit(str(args.binary.resolve(strict=True)), costs=True))
    print(json.dumps(result, sort_keys=True))
    if not args.baseline:
        assert result["absoluteErrors"] == 0 and result["streamCompletions"] == 1
        assert result["timingAssessment"] == "no-signal"
        assert result["exactLatencyThreshold"] == result["exactRateThreshold"] == "slower"
        assert result["zeroComparison"] == "insufficient"
        assert result["ambiguousSpeedSamples"] == 0
        assert result["outputPerJoule"] == "5.56" and result["matchedPerJoule"] == "2.78 → 1.39"
        assert result["comparisonTokens"] == result["localFinanceTokens"] == 110
        assert result["comparisonRecords"] == result["localFinanceRecords"] == result["energyObservations"] == 2
        assert result["longPrompts"] == 0 and result["unpricedRecords"] == 1
        assert result["beforeMs"] == 200.49 and result["afterMs"] == 249.51
        assert result["ollamaLoadMs"] == 0.375 and result["ollamaTotalMs"] == 1.625
        assert result["vllmQueueMs"] == 12.375
