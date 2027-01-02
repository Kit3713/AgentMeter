function reading(state, host, preset) {
    const now = Math.floor(Date.now() / 1000);
    const quota = preset === "quota";
    return JSON.stringify({
        schema: 1, host: host, scope: host === "@local" ? "local" : host === "@fleet" ? "fleet" : "machine",
        source: "cached", state: state, observedAt: now - 5, validUntil: now + 30,
        title: quota ? "AG Claude/GPT 5h 32% left" : "2 waiting",
        detail: quota ? "Reset in 5m · 1 busy" : "1 busy · 30 MB/s AI writes",
        compact: quota ? "AG Claude/GPT 5h 32% left · Reset in 5m" : "2 waiting · 1 busy",
        preset: preset || "attention", metrics: quota ? [
            {id: "quota.left", label: "Allowance left", text: "32%"},
            {id: "quota.reset", label: "Plan reset", text: "in 5m"},
            {id: "agents.busy", label: "Busy", text: "1"},
            {id: "timers.active", label: "Active timers", text: "1"}
        ] : [
            {id: "ai.writes", label: "AI writes", text: "30 MB/s"},
            {id: "ai.power", label: "Estimated AI power", text: "18.7 W"}
        ], quotas: [
            {provider: 3, label: "AG Claude/GPT", leftPct: 32, minutes: 300, reset: now + 300,
                forecast: "≈2m left", forecastUntil: now + 30},
            {provider: 0, label: "Codex", leftPct: 86, minutes: 10080, reset: now + 86400}
        ]
    });
}
