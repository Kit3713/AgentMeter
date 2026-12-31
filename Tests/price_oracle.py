"""Compare the bundled C price calculator with independent decimal arithmetic.

Use Python 3.9+ and a C11 compiler on Linux or macOS. This reads the list
rates in Pricing.h as decimal literals. It tests the calculation, not the
publisher's rate card. All inputs are synthetic. Nothing contacts a service.
"""
from datetime import datetime, timezone
from decimal import Decimal, getcontext
import os
from pathlib import Path
import random
import re
import shlex
import subprocess
import tempfile


HEADER = Path(__file__).resolve().parents[1] / "SharedCore/include/Pricing.h"
SEED = 9231
CASES_PER_MODEL = 300
TOLERANCE = Decimal("1e-11")
FIELDS = ("priced", "assumed", "input", "read", "write", "output", "cache effect")
# Monday 1970-01-05, Saturday 1970-01-03, and the 2027 UTC price change.
TIMES = (345600+3599, 345600+3600, 345600+14400, 345600+21600, 345600+36000,
         172800+7200, 1798761599, 1798761600)

PROBE = r"""
#include "Pricing.h"
#include <stdio.h>

int main(void) {
    int index;
    long long t, fresh, cached, output, total, quick, extended;
    printf("%d\n", am_rate_count());
    while (scanf("%d%lld%lld%lld%lld%lld%lld%lld", &index, &t, &fresh, &cached,
                 &output, &total, &quick, &extended) == 8) {
        const char *name = am_rate_at(index).model;
        if (!name) return 2;
        AMCost c = am_estimate(name, t, fresh, cached, output, total, quick, extended);
        printf("%s %d %d %.18g %.18g %.18g %.18g %.18g\n",
               name, c.priced, c.assumed, c.input, c.read, c.write, c.output, c.cacheEffect);
    }
    return 0;
}
"""


def rates():
    table = HEADER.read_text(encoding="utf-8").split("am_rates[] = {", 1)[1].split("};", 1)[0]
    rows = re.findall(r'\{\s*"([^"]+)"\s*,([^}]+)\}', table)
    if not rows or len({model for model, _ in rows}) != len(rows):
        raise ValueError("Empty or duplicate model in the bundled rates")
    return [(model, tuple(map(Decimal, values.split(",")))) for model, values in rows]


def requests(catalog):
    rng = random.Random(SEED)
    for i, (_, rate) in enumerate(catalog):
        threshold = int(rate[5])
        for k in range(CASES_PER_MODEL):
            timestamp = TIMES[k] if k < len(TIMES) else rng.randint(1200000000, 1920000000)
            fresh, cached, output = (rng.randrange(500000) for _ in range(3))
            # At and around each boundary the prompt size includes cache hits.
            if k < 3 and threshold > 0:
                cached = rng.randrange(1, threshold)
                fresh = threshold - cached + k - 1
            total = rng.randrange(fresh + 1)
            extended = rng.randrange(total + 1)
            short = total - extended if k % 3 == 1 else rng.randrange(total - extended + 1)
            yield i, timestamp, fresh, cached, output, total, short, extended


def expected(model, rate, request):
    _, timestamp, fresh, cached, output, writes, short, extended = request
    i, r, o, s, e, threshold, long_input, long_output = rate
    day = datetime.fromtimestamp(timestamp, timezone.utc)
    high = threshold > 0 and fresh + cached > threshold
    if threshold < 0:
        high = day.weekday() < 5 and day.hour in (1, 2, 3, 6, 7, 8, 9)
    scale = Decimal("0.000001")
    if model in ("gemini-3.6-flash", "gemini-3.8-flash") and day.year >= 2027:
        scale *= 2
    input_scale = scale * (long_input if high else 1)
    output_scale = scale * (long_output if high else 1)
    assumed = threshold < 0 or (s != 0 and extended + short < writes)
    ordinary = fresh - writes if s else fresh
    written = (writes - extended) * s + extended * e if s else 0
    components = (ordinary*i*input_scale, cached*r*input_scale, written*input_scale, output*o*output_scale)
    # Use the two complete invoices. The C code uses only changed tokens.
    all_fresh = (fresh + cached)*i*input_scale + output*o*output_scale
    return 1, int(assumed), *components, all_fresh - sum(components)


def calculate(requests):
    with tempfile.TemporaryDirectory(prefix="agentmeter-prices-") as cwd:
        directory = Path(cwd)
        program = directory / "probe"
        source = directory / "probe.c"
        source.write_text(PROBE, encoding="utf-8")
        cc = shlex.split(os.environ.get("CC") or "cc")
        subprocess.run([*cc, "-std=c11", "-Wall", "-Werror", "-I", str(HEADER.parent),
                        str(source), "-o", str(program)], check=True, cwd=cwd, timeout=60)
        data = "".join(" ".join(map(str, request)) + "\n" for request in requests)
        return subprocess.run([str(program)], input=data, text=True, capture_output=True,
                              check=True, cwd=cwd, timeout=60).stdout.splitlines()


def main():
    getcontext().prec = 50
    catalog = rates()
    cases = list(requests(catalog))
    rows = calculate(cases)
    if not rows or int(rows[0]) != len(catalog) or len(rows) != len(cases) + 1:
        raise AssertionError("C and Python must process the same catalog and all requests")
    maximum = Decimal(0)
    for request, row in zip(cases, rows[1:]):
        model, rate = catalog[request[0]]
        name, *columns = row.split()
        if name != model or len(columns) != len(FIELDS):
            raise AssertionError(f"Unexpected result for {model} with {request}: {row}")
        for field, actual, reference in zip(FIELDS, map(Decimal, columns), expected(model, rate, request)):
            error = abs(actual - reference)
            if not error.is_finite() or error >= TOLERANCE:
                raise AssertionError(f"{model} {field} with {request} expected {reference}, got {actual}")
            maximum = max(maximum, error)
    print(f"PASS {len(cases)} decimal comparisons over {len(catalog)} rates, "
          f"maximum absolute component error {maximum} USD")


if __name__ == "__main__":
    main()
