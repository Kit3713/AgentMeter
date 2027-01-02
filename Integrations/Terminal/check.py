"""Run with python3 -IB. Never connect to the user's CLI or tmux server."""
import argparse
import concurrent.futures
import json
import os
from pathlib import Path
import shutil
import socket
import statistics
import subprocess
import sys
import tempfile
import time
import tomllib
import zipfile

SRC = Path(__file__).resolve().parent
GO = shutil.which("go")
TMUX = shutil.which("tmux")
LUA = shutil.which("lua") or shutil.which("lua5.4")


def run(*cmd, env, cwd, check=True, timeout=10):
    return subprocess.run(cmd, env=env, cwd=cwd, check=check, capture_output=True, text=True, timeout=timeout)


def script(path, body):
    path.write_text("#!" + sys.executable + " -IB\n" + body, encoding="utf-8")
    path.chmod(0o700)


def stage_package(root, env):
    for name in ("first", "repeat"):
        run(sys.executable, "-IB", SRC / "package.py", "--output", root / name, env=env, cwd=root)
    for file in ("agentmeter-terminal.zip", "SHA256SUMS"):
        assert (root / "first" / file).read_bytes() == (root / "repeat" / file).read_bytes()
    with zipfile.ZipFile(root / "first/agentmeter-terminal.zip") as package:
        assert package.testzip() is None and len(package.namelist()) == 13
        package.extractall(root)
    src = root / "agentmeter-terminal"
    go_env = dict(env, GOWORK="off", GOTOOLCHAIN="local", CGO_ENABLED="0", GOPROXY="off",
                  PATH=str(Path(GO).parent) + ":/usr/bin:/bin")
    if os.environ.get("AM_TEST_GOCACHE"):
        go_env["GOCACHE"] = os.environ["AM_TEST_GOCACHE"]
    tests = run(GO, "test", "-p", "2", "-buildvcs=false", "-trimpath", "-count=1", ".",
                cwd=src, env=go_env, timeout=180)
    print(tests.stdout.strip())
    prefix = Path(env["HOME"]) / ".local"
    run("/bin/sh", "install.sh", prefix, env=go_env, cwd=src, timeout=180)
    assert run("/bin/sh", "install.sh", prefix, env=go_env, cwd=src, check=False).returncode != 0
    config = prefix / "share/agentmeter-terminal"
    for file in config.glob("*.sh"):
        run("/bin/sh", "-n", file, env=env, cwd=root)
    print("PASS deterministic terminal source ZIP, Go tests, offline build and no overwrite")
    return prefix / "bin/agentmeter-terminal", config


def fake_cli(path):
    script(path, r'''
import json,sys,os,time
from pathlib import Path
root=Path(os.environ["TMPDIR"])
assert "AM_SYNTHETIC_UNUSED" not in os.environ
args=sys.argv[1:]
assert args[:2]==["glance","--preset"] and args[3:7]==["--json","--watch","--interval","15"]
assert len(args) in (7,8,9)
preset=args[2]
host="@fleet" if "--fleet" in args else args[-1] if "--machine" in args else "@local"
scope={"@fleet":"fleet","@local":"local"}.get(host,"machine")
with (root/"calls").open("a") as f: print(host,preset,file=f)
last=None
for _ in range(180):
    state="denied" if host=="revoked" or (root/"revoked").exists() else "partial"
    if state!=last:
        last=state
        now=int(time.time())
        row=dict(schema=1,preset=preset,scope=scope,host=host,source="cached",state=state,
            observedAt=now-4,validUntil=now+35,compact="2 waiting · 1 busy",
            quotas=[dict(provider=3,label="AG Claude/GPT",leftPct=14.5,minutes=300,
                         reset=now+300,forecast="≈2m left",forecastUntil=now+35)])
        print(json.dumps(row, ensure_ascii=False), flush=True)
    time.sleep(0.1)
''')


def check_configs(root, env, config):
    command = tomllib.loads((config / "starship.toml").read_text())["custom"]["agentmeter"]
    assert not command["unsafe_no_escape"] and command["when"]
    line = run("/bin/sh", "-c", command["command"], cwd=root, env=env).stdout
    assert "AM Local" in line and "2 waiting" in line
    scripts = Path(env["HOME"]) / ".local/bin"
    script(scripts / "sketchybar", "import json,sys;print(json.dumps(sys.argv[1:]))")
    cmd = json.loads(run("/bin/sh", config / "sketchybar-item.sh", cwd=root, env=env).stdout)
    assert cmd[:4] == ["--add","item","agentmeter","right"]
    assert cmd[-1].startswith("script=")
    for _ in range(10):
        output = run("/bin/sh", "-c", cmd[-1][7:], cwd=root, env=env).stdout
        if "15% left" in output:
            break
        time.sleep(0.05)
    values = json.loads(output)
    assert values[:2] == ["--set","agentmeter"] and "15% left" in values[-1]
    run(sys.executable, "-IB", SRC / "test_iterm.py", config / "AgentMeter.py", cwd=root, env=env)
    print("PASS Starship shell invocation, synthetic SketchyBar and iTerm2 RPC")
    if LUA:
        run(LUA, SRC / "test_wezterm.lua", config / "wezterm.lua", cwd=root, env=env)
        print("PASS WezTerm Lua event and argument tests with a synthetic window")
    else:
        print("SKIP Lua interpreter missing")
    if TMUX:
        def tmux(*args, check=True):
            return run(TMUX, "-S", root / "private-tmux", "-f", "/dev/null", *args,
                       cwd=root, env=env, check=check)
        try:
            tmux("new-session", "-d", "-s", "am-check", "/bin/sleep", "20")
            tmux("set-option", "-g", "status-right-length", "40")
            for _ in range(2):
                tmux("source-file", config / "tmux.conf")
            # show-options can escape quotes and dollars for display. Inspect
            # the actual format and execute only the expected fixed command.
            value = tmux("display-message", "-p", "#{status-right}").stdout
            assert value.count("agentmeter-terminal") == 1, value
            assert tmux("show-options", "-gv", "status-right-length").stdout.strip() == "100"
            tmux("set-option", "-g", "status-right-length", "150")
            tmux("source-file", config / "tmux.conf")
            assert tmux("show-options", "-gv", "status-right-length").stdout.strip() == "150"
            command = "~/.local/bin/agentmeter-terminal --target @local --preset attention --style icons"
            assert f"#({command})" in value, value
            tmux("run-shell", "-c", root, command + " > ./tmux-output")
            segment = (root / "tmux-output").read_text(encoding="utf-8")
            assert "AM Local" in segment and "2 waiting" in segment, segment
            print("PASS private tmux load, reload and status command execution")
        finally:
            tmux("kill-server", check=False)
    else:
        print("SKIP tmux missing")


def exercise(root, env, binary, config):
    def invoke(*args, check=True):
        return run(binary,*args,cwd=root,env=env,check=check).stdout.strip()

    def expect(text,*args):
        for _ in range(20):
            line=invoke(*args)
            if text in line:
                return line
            time.sleep(0.07)
        raise AssertionError((text,line))

    with socket.socket(socket.AF_UNIX) as probe:
        probe.bind(str(root/"test.sock"))
    local_env=dict(env,PATH=str(binary.parent))
    assert "unavailable" in run(binary,cwd=root,env=local_env).stdout
    assert "settings" in invoke("--target=x;echo",check=False)
    fake_cli(binary.parent / "agentmeter")
    (binary.parent/"agentmeter").chmod(0o777)
    assert "unavailable" in run(binary,cwd=root,env=local_env).stdout
    (binary.parent/"agentmeter").chmod(0o700)
    assert shutil.which("agentmeter",path=env["PATH"]) == str(binary.parent / "agentmeter")
    try:
        expect("2 waiting")
        with concurrent.futures.ThreadPoolExecutor(max_workers=4) as pool:
            lines = list(pool.map(lambda _:invoke(),range(12)))
        assert all("2 waiting" in line for line in lines)
        times=[]
        for _ in range(20):
            start=time.perf_counter()
            assert "2 waiting" in invoke()
            times.append(1000*(time.perf_counter()-start))
        assert (root/"calls").read_text().splitlines()==["@local attention"]
        print(f"PASS 33 local reads, 1 stream, warm client median {statistics.median(times):.2f} ms, p95 {sorted(times)[18]:.2f} ms")
        check_configs(root,env,config)
        assert "builder" in expect("partial","--target","builder","--preset","build")
        line=expect("≈2m","--target","@fleet","--preset","quota","--plan","ag-claude","--forecast")
        assert "AM Fleet" in line and "15% left" in line
        assert "unavailable" in invoke("--target","fifth")
        assert len((root/"calls").read_text().splitlines())==4
        (root/"revoked").touch()
        assert "2 waiting" not in expect("access denied")
        print("PASS selected reporter, aggregate, cap and clearing the display after denial")
    finally:
        invoke("--stop")
        for _ in range(100):
            if not list(root.glob("am-panel-*/v1.sock")):
                break
            time.sleep(0.015)
        assert not list(root.glob("am-panel-*/v1.sock"))


def main():
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--build-only",action="store_true")
    opt=parser.parse_args()
    assert GO and __debug__
    with tempfile.TemporaryDirectory(prefix="am-test-",dir="/tmp") as temp:
        root=Path(temp).resolve()
        assert len(str(root))<70
        home=root/"home with space"
        home.mkdir()
        env=dict(HOME=str(home),TMPDIR=str(root),PATH=str(home/".local/bin")+":/usr/bin:/bin",AM_SYNTHETIC_UNUSED="1",
                 SHELL="/bin/sh",TERM="xterm-256color",LANG="en_US.UTF-8",LC_ALL="C",
                 TMUX_TMPDIR=str(root),XDG_CONFIG_HOME=str(home),XDG_CACHE_HOME=str(home))
        binary,config=stage_package(root,env)
        if not opt.build_only:
            exercise(root,env,binary,config)


if __name__=="__main__":
    try:
        main()
    except subprocess.CalledProcessError as error:
        print(error.stdout[-1200:],error.stderr[-1200:],file=sys.stderr)
        raise
