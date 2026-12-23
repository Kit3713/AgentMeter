# Getting help

- [Ask a question](https://github.com/Kit3713/AgentMeter/discussions/categories/q-a) about setup, quota windows or an unfamiliar metric.
- [Share an idea](https://github.com/Kit3713/AgentMeter/discussions/categories/ideas) for a new integration, dashboard view or CLI query.
- [Report a reproducible measurement problem](https://github.com/Kit3713/AgentMeter/issues/new?template=measurement.md). Include the app version, OS, provider, time window, and whether each reading shows usage or remaining balance.
- [Report sensitive issues privately](SECURITY.md).

For missing data, check **Diagnostics** first. Compare **Quotas** with `agentmeter quotas` and **Agents** with `agentmeter agents --json`. A busy session needs an activity signal. A provider can log tokens without reporting any subscription limits. Consult the [coverage table](README.md) before assuming a missing field is a zero.

Share invented examples. Remove account labels, session names, paths, IDs and project information before posting.
