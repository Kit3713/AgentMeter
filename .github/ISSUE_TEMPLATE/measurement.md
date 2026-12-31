---
name: Bug or inaccurate reading
about: Help reproduce a dashboard, CLI or installer problem
title: ""
---

## What went wrong?

What did you expect, and what did AgentMeter show? For CPU, specify whole-machine percent or percent per core.

## How to reproduce

Include the smallest example you can share. For counters, include the comparison tool, interval, time range and whether child tools were included.

## For a measurement or chart

- Which value or point, units and [calculation](https://github.com/Kit3713/AgentMeter/blob/main/docs/measurement-audit.md) are you comparing?
- Which data source, time zone, filter, sample age and coverage apply to each reading?
- Was the reading zero, unavailable or stale? Was this the local machine, one selected reporter or the Fleet total?
- If possible, give a short arithmetic example with invented numbers that reproduces the difference.

## Environment

- AgentMeter version and installation method
- OS, chip and number of logical cores
- Agent or runtime and version

Please use invented data. Remove prompts, account details, paths, machine names, secrets and private process names. Do not attach raw session logs.

For the Qt desktop app, include whether you used the Setup EXE, AppImage or a source build, your Linux desktop or Windows version, whether a tray icon appeared, and whether the CLI used a live dashboard or a snapshot. Include the field and reporting count for missing usage. A short synthetic JSONL record helps us add a regression test.
