// Shared by QML and the two shell applets. Only the AgentMeter CLI computes
// metrics. Settings select a public presentation and a cached scope.
function presets() {
    return ["attention", "quota", "build", "local", "fleet"];
}

function alias(value) {
    return typeof value === "string" && /^[A-Za-z0-9][A-Za-z0-9_-]{0,31}$/.test(value)
        && !/^[A-Fa-f0-9]{32}$/.test(value);
}

function validTarget(target) {
    return target === "@local" || target === "@fleet" || alias(target);
}

function scopeChoices(configured) {
    return alias(configured) ? ["@local", "@fleet", configured] : ["@local", "@fleet"];
}

function command(target, preset, watch) {
    if (!validTarget(target) || presets().indexOf(preset) < 0)
        return [];
    const argv = ["agentmeter", "glance", "--json", "--preset", preset];
    if (target === "@fleet")
        argv.push("--fleet");
    else if (target !== "@local")
        argv.push("--machine", target.toLowerCase());
    if (watch)
        argv.push("--watch", "--interval", "30");
    return argv;
}

// Plasma's executable engine accepts a command string. The only nonconstant
// token is a checked nickname. Never pass an arbitrary argument or shell code.
function snapshotCommand(target, preset) {
    const argv = command(target, preset, false);
    return argv.length ? "timeout -k 2s 10s " + argv.join(" ") : "";
}

function scopeFor(target) {
    if (target === "@fleet")
        return "fleet";
    if (target === "@local")
        return "local";
    return "machine";
}

function publicText(value, limit) {
    if (typeof value !== "string" || !value.trim() || value.length > limit)
        return "";
    // No markup, controls, bidi overrides, URLs, IDs or absolute paths.
    if (/[<>](?![0-9])|[\\\u0000-\u001f\u007f-\u009f\u202a-\u202e\u2066-\u2069]/.test(value)
        || /(?:^|[\s(=])(?:~|\.{1,2}|[a-zA-Z]:)?\//.test(value)
        || /\/\/|\S@\S|[a-f0-9]{32}/i.test(value))
        return "";
    return value.trim();
}

function integer(value) {
    return Number.isSafeInteger(value) && value >= 0;
}

function empty(state) {
    return {state: state, title: "", detail: "", compact: "", metrics: [], quotas: [],
            observedAt: null, expires: 0, received: 0, source: ""};
}

function parseReading(line, target, preset, now) {
    if (!validTarget(target) || presets().indexOf(preset) < 0)
        return empty("invalid");
    if (typeof line !== "string" || line.length > 16384 || !integer(now))
        return empty("unavailable");
    let data;
    try {
        data = JSON.parse(line);
    } catch (_) {
        return empty("unavailable");
    }
    if (!data || data.schema !== 1 || data.scope !== scopeFor(target) || data.preset !== preset)
        return empty("unavailable");
    const stamp = integer(data.observedAt) ? data.observedAt
        : integer(data.ageSeconds) ? now - data.ageSeconds : null;
    if (["stale", "denied", "unavailable"].indexOf(data.state) >= 0) {
        const hidden = empty(data.state);
        if (data.source === "cached")
            hidden.source = "cached";
        if (data.state === "stale" && integer(stamp) && stamp <= now
            && typeof data.host === "string" && data.host.toLowerCase() === target.toLowerCase())
            hidden.observedAt = stamp;
        return hidden;
    }
    if (data.state !== "fresh" && data.state !== "partial")
        return empty("unavailable");
    if (typeof data.host !== "string" || data.host.toLowerCase() !== target.toLowerCase()
        || !Array.isArray(data.metrics) || data.metrics.length > 8
        || !Array.isArray(data.quotas) || data.quotas.length > 32)
        return empty("unavailable");

    const frame = empty(data.state);
    frame.received = now;
    frame.observedAt = stamp;
    // A stopped feed may not keep a value on screen indefinitely. The CLI
    // can provide a stricter expiry (including a grant or quota rollover).
    if (data.validUntil != null && !integer(data.validUntil))
        return empty("unavailable");
    if (data.validUntil == null && stamp === null)
        return empty("unavailable");
    const fallback = Math.min(now + 35, stamp + (target === "@local" ? 90 : 150));
    frame.expires = Math.min(now + 65, data.validUntil == null ? fallback : data.validUntil);
    if (frame.observedAt !== null && (frame.observedAt < 0 || frame.observedAt > now + 10))
        return empty("unavailable");
    frame.source = data.source === "cached" ? data.source : "";
    frame.title = publicText(data.title, 120);
    frame.detail = publicText(data.detail, 320);
    frame.compact = publicText(data.compact, 120);
    frame.waitPartial = data.waitingComplete === false && integer(data.waiting);
    frame.idle = data.state === "fresh" && data.waitingComplete === true
        && data.waiting === 0 && data.busy === 0 && data.expired === 0;
    for (const item of data.quotas) {
        if (!item || typeof item.leftPct !== "number" || item.leftPct < 0 || item.leftPct > 100
            || !Number.isFinite(item.leftPct) || (item.minutes !== 300 && item.minutes !== 10080))
            continue;
        const label = publicText(item.label, 80);
        if (!label || (item.reset != null && !integer(item.reset)))
            continue;
        if (item.reset != null)
            frame.expires = Math.min(frame.expires, item.reset);
        const forecast = integer(item.forecastUntil) && item.forecastUntil > now
            ? publicText(item.forecast, 80) : "";
        if (forecast)
            frame.expires = Math.min(frame.expires, item.forecastUntil);
        const kind = integer(item.provider) && item.provider <= 4 ? item.provider : -1;
        frame.quotas.push({provider: kind, label: label, left: item.leftPct,
                           minutes: item.minutes, reset: item.reset || null, forecast});
    }
    if (!frame.title || !frame.compact || !frame.source)
        return empty("unavailable");
    for (const item of data.metrics) {
        if (!item || (frame.quotas.length && item.id === "quota.left"))
            continue;
        const label = publicText(item.label, 80);
        const text = publicText(item.text, 96);
        if (label && text)
            frame.metrics.push({label: label, text: text});
    }
    // The CLI headline and its detail may repeat the exact same plan shown
    // on the bars. Keep compact text intact for the text-only panel.
    if (frame.quotas.length && preset === "quota") {
        frame.title = "";
        frame.detail = "";
    }
    return atTime(frame, now);
}

function atTime(frame, now) {
    if (!frame || !integer(now))
        return empty("unavailable");
    if ((frame.state === "fresh" || frame.state === "partial")
        && (now >= frame.expires || now < frame.received)) {
        const stale = empty("stale");
        stale.source = frame.source;
        stale.observedAt = frame.observedAt;
        return stale;
    }
    return frame;
}

function choose(frame, provider, minutes) {
    for (const row of frame.quotas) {
        if ((provider === -1 || row.provider === provider) && (!minutes || minutes === row.minutes))
            return row;
    }
    return null;
}

function percentage(left) {
    if (left > 0 && left < 1)
        return "<1%";
    if (left > 99 && left < 100)
        return ">99%";
    return Math.round(left) + "%";
}

function colors(provider, palette) {
    const accents = [
        ["#407cf6", "#80bfff", "#d5eeff", "#91baff", "#6d78fb"],
        ["#c45c40", "#ef916e", "#ffc6a2", "#ec8a65", "#d97757"],
        ["#3186ff", "#00b95c", "#fbbc04", "#fc413d"],
        ["#3186ff", "#00b95c", "#fbbc04", "#fc413d", "#d97757"],
        ["#7691b2", "#afc6ea", "#e0edff", "#98afcc", "#829cbc"]
    ];
    if (palette === 2)
        return ["#1ca88b", "#70f4ca"];
    if (palette === 3)
        return ["#4285ed", "#8cd8ff"];
    if (palette === 4)
        return ["#eb8300", "#ffda6b"];
    if (palette === 5)
        return ["#006fcc", "#006fcc"];
    return accents[provider] || ["#707f9a", "#aabbd1"];
}

function atlas(palette, dark) {
    const index = integer(palette) && palette < 6 ? palette : 0;
    return "marks/" + index + (dark ? "-dark" : "-light") + ".png";
}
