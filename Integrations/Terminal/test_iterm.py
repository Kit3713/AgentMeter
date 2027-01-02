"""Synthetic RPC host. No iTerm2 connection."""
import asyncio
import runpy
import sys
import types


class Component:
    def __init__(self, **kwargs):
        assert kwargs["update_cadence"] == 15 and len(kwargs["knobs"]) == 8

    async def async_register(self, connection, render):
        assert "2 waiting" in await render({})
        assert "15% left" in await render({"preset": "quota", "plan": "ag-claude"})
        assert "check settings" in await render({"target": "bad;alias"})


sys.modules["iterm2"] = types.SimpleNamespace(
    CheckboxKnob=lambda *args: args, StringKnob=lambda *args: args,
    StatusBarComponent=Component, StatusBarRPC=lambda func: func)
asyncio.run(runpy.run_path(sys.argv[1])["main"](None))
