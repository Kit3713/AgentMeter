# AgentMeter for Claude Code and Codex

Install AgentMeter 0.9.0 or later. Check that `agentmeter --version` works from the same terminal as your agent. Follow the [installation and removal guide](https://github.com/Kit3713/AgentMeter/blob/main/docs/agent-plugins.md) to add the local marketplace to either client.

Try “Which of my limits could interrupt this build first?” or “Notify me when Claude reaches 80% of its weekly allowance.” Use the ID returned for a watchdog to check, cancel or acknowledge it later.

The plugin starts `agentmeter mcp` locally. It can read plan, daily activity, resource, power, diagnostic and timer summaries. It can create or change a local timer. Fleet reads use existing permissions. Tool results can include machine aliases and usage figures that your agent sends to its model. Choose what to share in the agent's tool permissions.
