"""Check the actual packaged options and packet transforms without a running desktop."""
import ast
import configparser
import json
import operator
from pathlib import Path
import re
import struct
import sys
import zlib


def check(condition, context):
    if not condition:
        raise ValueError(context)


def parse(root):
    text = (root / "AgentMeter.ini").read_text(encoding="ascii")
    for name in ("Fields", "Colors", "Rows"):
        key = f"@Include=#@#{name}.inc"
        check(text.count(key) == 1, "Missing declaration " + name)
        text = text.replace(key, (root / "@Resources" / (name + ".inc")).read_text(encoding="ascii"))
    check("@include" not in text.lower(), "Unknown included measure")
    cfg = configparser.ConfigParser(interpolation=None, delimiters=("=",), strict=True)
    cfg.optionxform = str
    cfg.read_string(text)
    check([s for s in cfg if cfg[s].get("Measure") == "Plugin"] == ["Packet"], "Unexpected plugin")
    packet = cfg["Packet"]
    check(packet["Plugin"] == "RunCommand" and packet["Program"] == r'""#@#Reader\AgentMeter.Rainmeter.exe""'
          and packet["Parameter"] == "#Tab# #Scope# #Page#" and packet["State"] == "Hide"
          and int(packet["Timeout"]) == 9500, "Unexpected launcher")
    check(all(name not in text.lower() for name in ("!writekeyvalue", "powershell", "cmd.exe",
          "webparser", "://", "outputfile", "measure=script")), "Unexpected request or file write")
    check(text.count("Program=") == 1 and text.count("Parameter=") == 1, "Unexpected command")
    for section in cfg.values():
        for option, value in section.items():
            if option.endswith("Action"):
                actions = re.findall(r'\[!(?:SetVariable|UpdateMeasure(?:Group)?|UpdateMeter|Redraw|CommandMeasure)'
                                     r'(?:[A-Za-z0-9 *"-]|\[(?:NextPage|Dispatch:0)\])*\]', value)
                check("".join(actions) == value, "Unrecognized action " + value)
                for action in actions:
                    if action.startswith("[!CommandMeasure"):
                        check(action == '[!CommandMeasure Packet "Run"]', "Unrecognized command")
    check(len([s for s in cfg if cfg[s].get("Group") == "Extract"]) == 34, "Missing fields")
    check(all(section.get("DynamicVariables") == "1" for section in cfg.values() if "Hidden" in section),
          "Stale dynamic visibility")
    check(all(f"Palette{i}" in cfg for i in range(6)), "Missing palette")
    check(all(f"Tab{t}" in cfg for t in ("Plans", "Fleet", "Build")), "Missing view")
    check(all(f"Use{t}" in cfg for t in ("Local", "Machine", "All")), "Missing scope")
    return cfg


def extract(cfg, raw):
    fields = {}
    for name in cfg.sections():
        source = cfg[name]
        if source.get("Group") != "Extract":
            continue
        check(source["RegExpSubstitute"] == "1" and source["DynamicVariables"] == "1" and
              source["UpdateDivider"] == "-1" and source["String"] == "~[Packet]", name)
        value = "~" + raw
        replacements = re.findall(r'"([^"]+)":"([^"]+)"', source["Substitute"])
        check(len(replacements) == 2, "Missing fallback")
        for pattern, replacement in replacements:
            value = re.sub(pattern, replacement, value)
        fields[name] = value
    return fields


# Evaluate only the fixed integer comparison and visibility subset used here.
# No script, subprocess or Rainmeter action is executed by these checks.
def expression(formula, values):
    formula = re.sub(r'\[([A-Za-z0-9]+)(?::0)?\]|#([A-Za-z]+)#',
                     lambda m: str(int(values[m[1] or m[2]])), formula)
    formula = formula.replace("&&", " and ").replace("||", " or ").replace("<>", "!=")
    formula = re.sub(r"(?<![!<>])=", "==", formula).replace("? 1 : 0", "")
    operations = {ast.Gt: operator.gt, ast.Lt: operator.lt, ast.GtE: operator.ge,
                  ast.Eq: operator.eq, ast.NotEq: operator.ne, ast.Mult: operator.mul,
                  ast.Add: operator.add, ast.Sub: operator.sub, ast.Mod: operator.mod}

    def compute(node):
        if isinstance(node, ast.Constant) and type(node.value) is int:
            return node.value
        if isinstance(node, ast.Name):
            return int(values[node.id])
        if isinstance(node, ast.BoolOp):
            return (all if isinstance(node.op, ast.And) else any)(map(compute, node.values))
        if isinstance(node, ast.Compare) and len(node.ops) == 1:
            return operations[type(node.ops[0])](compute(node.left), compute(node.comparators[0]))
        if isinstance(node, ast.BinOp):
            return operations[type(node.op)](compute(node.left), compute(node.right))
        if isinstance(node, ast.Call) and node.func.id == "Max":
            return max(map(compute, node.args))
        raise ValueError(formula)

    return int(compute(ast.parse(formula, mode="eval").body))


def protocol(cfg, cases):
    def evaluate(raw, inputs=None):
        values = extract(cfg, raw)
        key = int(values["RequestKey"])
        values.update(Clock=11644473600 + int(values["Issued"]), Packet=1, Tab=key // 1000, Scope=key // 100 % 10,
                      Page=key % 100, Numbers=1, Interval=60, Palette=0)
        values.update(inputs or {})
        for name in ("Bound", "Live", "TimedOut", "Age"):
            values[name] = expression(cfg[name]["Formula"], values)
        visible = {name for name in cfg if "Hidden" in cfg[name] and not expression(cfg[name]["Hidden"], values)}
        return values, visible

    for case, raw in cases.items():
        projected = extract(cfg, raw)
        check(list(projected.values()) == raw.split("|")[1:-1], "Packet mismatch " + case)
        state, visible = evaluate(raw)
        check(state["Bound"] == 1 and "Host" in visible, "Missing source " + case)
        if case in {"stale", "denied", "unavailable", "deadline"}:
            check(state["Live"] == 0 and not any(s.startswith(("Reading", "Logo")) for s in visible), case)
    raw = cases["plans"]
    state, visible = evaluate(raw)
    check(state["Age"] == 17 and {"Logo1", "Track1", "Detail1", "Reading1", "PageLink"} <= visible, "Missing plans")
    check(cfg["TrackY1"]["Formula"] == "(([Col1]+[Line1]*10)/16)" and
          (int(state["Col3"]) + int(state["Line3"]) * 10) // 16 == 75*3, "Track frame mismatch")
    check("Reading1" not in evaluate(raw, {"Numbers": 0})[1], "Hidden percentages")
    check("Reading2" in evaluate(cases["next"], {"Numbers": 0})[1], "Unknown brand needs a value")
    check("Reading1" in evaluate(cases["build"], {"Numbers": 0})[1], "Metric hidden as a logo")
    check("PageLink" not in evaluate(cases["build"])[1], "Unexpected one-page control")
    check("Logo1" not in evaluate(cases["fleet"])[1], "Metrics are not forecasts")
    _, expired = evaluate(raw, {"Clock": 11644473600 + int(state["Deadline"])})
    check("Expiry" in expired and "Reading1" not in expired and "Host" in expired, "Expired logo remained")
    for mismatch in ({"Scope": 0}, {"Page": 1}, {"Tab": 3}, {"Packet": 101}, {"Clock": 11644473600}):
        values, output = evaluate(raw, mismatch)
        check(not values["Bound"] and not {"Host", "Reading1", "PageLink", "Logo2"} & output,
              "A late reply leaked into a different view")
    for damaged in ("", "ignored", raw[:-1], raw+"extra|", raw.replace("AM1", "AM2")):
        check(set(extract(cfg, damaged).values()) == {"0", "-"}, "Damaged packet exposed data")
    checks = cfg["Schedule"]["IfCondition"]
    for duration in (0, 1, 30, 60, 120):
        count = sum(expression(checks, dict(Schedule=n, Interval=duration)) for n in range(1, 121))
        check(count == (120 // duration if duration >= 30 else 0), "Unexpected polling cadence")
    for current, expect in ((dict(Want=0, Started=0, Dispatch=20), 0),
                            (dict(Want=1, Started=20, Dispatch=21), 0),
                            (dict(Want=1, Started=5, Dispatch=20), 1)):
        check(expression(cfg["Dispatch"]["IfCondition"], current) == expect, "Outstanding request")


def art(resources):
    expected = {f"{palette}-{provider}.png" for palette in range(6) for provider in range(5)}
    check({p.name for p in (resources / "Marks").iterdir()} == expected | {"Bar-" + n for n in expected},
          "Missing plan sheets")
    for name in expected:
        bars = (resources / "Marks" / ("Bar-" + name)).read_bytes()
        check(struct.unpack_from(">IIBB", bars, 16) == (296, 303, 8, 6), "Unexpected bar strip " + name)
        data = (resources / "Marks" / name).read_bytes()
        check(data[:8] == bytes.fromhex("89504E470D0A1A0A") and
              struct.unpack_from(">IIBB", data, 16) == (480, 528, 8, 6), "Unexpected sheet " + name)
        pos = 8
        chunks = {}
        while pos < len(data):
            size, label = struct.unpack_from(">I4s", data, pos)
            content = data[pos+8:pos+8+size]
            check(zlib.crc32(label+content) == struct.unpack_from(">I", data, pos+8+size)[0], "Image CRC")
            chunks[label] = content
            pos += size + 12
        pixels = zlib.decompress(chunks[b"IDAT"])
        stride = 480*4 + 1
        check(len(pixels) == stride*528 and all(pixels[y*stride] == 0 for y in range(528)), "Bad PNG scanline")
        for frame in range(101):
            offset = frame // 10 * 48 * stride + frame % 10 * 48 * 4
            check(any(pixels[offset+y*stride+4:offset+y*stride+48*4+1:4].count(255) for y in range(48)),
                  "Missing frame " + str(frame))


if __name__ == "__main__":
    root, fixtures = map(Path, sys.argv[1:])
    protocol(parse(root), json.loads((fixtures / "packets.json").read_text()))
    art(root / "@Resources")
    print("Passed Rainmeter skin selectors, expiry, scope changes, action allowlist and 3,030 frame checks.")
