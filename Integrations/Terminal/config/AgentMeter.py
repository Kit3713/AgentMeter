"""AgentMeter status bar component for iTerm2's Python API."""
import asyncio
import os
import iterm2


async def segment(knobs):
    helper = os.path.expanduser("~/.local/bin/agentmeter-terminal")
    target = knobs.get("target", "@local")
    preset = knobs.get("preset", "attention")
    if any(not isinstance(knobs.get(key, ""), str) for key in ("target", "preset", "plan", "window")):
        return "AM · check settings"
    args = [helper, "--target=" + target, "--preset=" + preset,
            "--style=icons" if knobs.get("icons", True) else "--style=plain"]
    if knobs.get("idle"):
        args.append("--hide-idle")
    if preset == "quota":
        args.extend(["--plan=" + knobs.get("plan", "first"), "--window=" + knobs.get("window", "first")])
        if knobs.get("forecast", True):
            args.append("--forecast")
        if knobs.get("reset"):
            args.append("--reset")
    try:
        worker = await asyncio.create_subprocess_exec(
            *args, stdout=asyncio.subprocess.PIPE, stderr=asyncio.subprocess.DEVNULL,
            stdin=asyncio.subprocess.DEVNULL)
        try:
            data, _ = await asyncio.wait_for(worker.communicate(), timeout=0.4)
        finally:
            if worker.returncode is None:
                worker.kill()
                await worker.wait()
        if worker.returncode == 2:
            return "AM · check settings"
        if not worker.returncode and len(data) <= 640:
            return data.decode("utf-8").strip()
    except (OSError, UnicodeError, ValueError, asyncio.TimeoutError):
        pass
    return "AM · unavailable"


async def main(connection):
    component = iterm2.StatusBarComponent(
        short_description="AgentMeter",
        detailed_description="Saved activity, quota or build summary for one computer or Fleet",
        knobs=[
            iterm2.StringKnob("Computer", "@local, @fleet or saved nickname", "@local", "target"),
            iterm2.StringKnob("View", "attention, quota, build, local or fleet", "attention", "preset"),
            iterm2.StringKnob("Plan", "first, codex, claude, antigravity, ag-claude", "first", "plan"),
            iterm2.StringKnob("Plan window", "first, 5h or 7d", "first", "window"),
            iterm2.CheckboxKnob("Show status symbol", True, "icons"),
            iterm2.CheckboxKnob("Show available quota forecast", True, "forecast"),
            iterm2.CheckboxKnob("Show quota reset time", False, "reset"),
            iterm2.CheckboxKnob("Hide when fully idle", False, "idle"),
        ],
        exemplar="● AM Local · cached 4s · 1 waiting",
        update_cadence=15,
        identifier="io.github.kit3713.agentmeter.terminal")

    @iterm2.StatusBarRPC
    async def agentmeter_status(knobs):
        return await segment(knobs)

    await component.async_register(connection, agentmeter_status)


if __name__ == "__main__":
    iterm2.run_forever(main)
