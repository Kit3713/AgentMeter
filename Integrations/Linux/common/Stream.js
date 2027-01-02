// GJS and Cinnamon use an asynchronous, cancellable read loop. A source
// change invalidates both the pending read and the previous timer.
function subscribe(target, preset, publish, decodeBytes) {
    const argv = command(target, preset, true);
    if (!argv.length) {
        publish(empty("invalid"));
        return () => {};
    }

    let child = null;
    let cancel = null;
    let last = null;
    let deadline = 0;
    let restart = 0;
    const seconds = () => Math.floor(Date.now() / 1000);

    function setFrame(frame) {
        last = frame;
        publish(frame);
    }

    function stop() {
        const process = child;
        child = null;
        if (cancel)
            cancel.cancel();
        cancel = null;
        if (process)
            process.send_signal(15);
    }

    function lost() {
        stop();
        restart = seconds() + 30;
        if (!last || (last.state !== "denied" && last.state !== "stale"))
            setFrame(empty("unavailable"));
    }

    function start() {
        deadline = seconds() + 15;
        try {
            child = Gio.Subprocess.new(argv,
                Gio.SubprocessFlags.STDOUT_PIPE | Gio.SubprocessFlags.STDERR_SILENCE);
            cancel = new Gio.Cancellable();
            const process = child;
            const input = process.get_stdout_pipe();
            const pending = [];
            function read() {
                input.read_bytes_async(4096, GLib.PRIORITY_DEFAULT, cancel, (stream, result) => {
                    if (process !== child)
                        return;
                    try {
                        const bytes = stream.read_bytes_finish(result).get_data();
                        if (!bytes || !bytes.length) {
                            lost();
                            return;
                        }
                        for (const byte of bytes) {
                            if (byte === 10) {
                                const frame = parseReading(decodeBytes(new Uint8Array(pending)),
                                    target, preset, seconds());
                                pending.length = 0;
                                deadline = seconds() + 65;
                                setFrame(frame);
                            } else if (pending.length === 16384) {
                                lost();
                                return;
                            } else {
                                pending.push(byte);
                            }
                        }
                        read();
                    } catch (_) {
                        lost();
                    }
                });
            }
            read();
        } catch (_) {
            lost();
        }
    }

    setFrame(empty("loading"));
    start();
    const clock = GLib.timeout_add_seconds(GLib.PRIORITY_DEFAULT, 1, () => {
        const now = seconds();
        const current = atTime(last, now);
        if (current !== last)
            setFrame(current);
        if (child && now >= deadline)
            lost();
        else if (!child && now >= restart)
            start();
        return GLib.SOURCE_CONTINUE;
    });
    return () => {
        GLib.Source.remove(clock);
        stop();
        last = null;
    };
}

function logoRenderer(area, directory) {
    let row = null;
    let palette = 0;
    let image = null;
    let loaded = "";
    const id = area.connect("repaint", actor => {
        if (!row)
            return;
        const ctx = actor.get_context();
        try {
            const color = actor.get_theme_node().get_foreground_color();
            const name = atlas(palette, color.red + color.green + color.blue > 380);
            if (name !== loaded) {
                image = Cairo.ImageSurface.createFromPNG(directory + "/" + name);
                loaded = name;
            }
            const [width, height] = actor.get_surface_size();
            const size = Math.min(width, height);
            if (size <= 0)
                return;
            ctx.translate((width - size) / 2, (height - size) / 2);
            ctx.scale(size / 80, size / 80);
            ctx.rectangle(0, 0, 80, 80);
            ctx.clip();
            const start = -Math.PI / 2;
            const cut = start + (1 - row.left / 100) * Math.PI * 2;
            for (let level = 0; level < 2; level++) {
                if ((!level && row.left === 100) || (level && row.left === 0))
                    continue;
                ctx.save();
                if (row.left > 0 && row.left < 100) {
                    ctx.moveTo(40, 40);
                    ctx.arc(40, 40, 80, level ? cut : start, level ? start + 2 * Math.PI : cut);
                    ctx.closePath();
                    ctx.clip();
                }
                ctx.setSourceSurface(image, -row.provider * 80, -level * 80);
                ctx.paint();
                ctx.restore();
            }
        } finally {
            ctx.$dispose();
        }
    });
    return {
        update(next, color) {
            row = next && next.provider >= 0 ? next : null;
            palette = color;
            area.visible = row !== null;
            if (row)
                area.queue_repaint();
        },
        destroy() {
            area.disconnect(id);
            image = null;
            row = null;
        }
    };
}

function scopeName(target, translate) {
    return target === "@local" ? translate("This computer")
        : target === "@fleet" ? translate("Fleet")
        : alias(target) ? target : translate("Invalid selection");
}

function resetLabel(row) {
    if (!row.reset)
        return "";
    const reset = new Date(row.reset * 1000);
    return Number.isFinite(reset.getTime())
        ? reset.toLocaleString(undefined, {weekday: "short", hour: "2-digit", minute: "2-digit"}) : "";
}

// All text goes to plain-text labels. Collapse long menus to keep preferences
// reachable on a compact display. The selected quota is always included.
function presentation(frame, config, translate) {
    const state = {
        invalid: translate("Check machine"),
        loading: translate("Reading…"),
        unavailable: translate("Unavailable"),
        stale: translate("Out of date"),
        denied: translate("Access denied"),
        partial: translate("Partial"),
        fresh: translate("Current")
    }[frame.state];
    const scope = scopeName(config.target, translate);
    const row = choose(frame, config.provider, config.minutes);
    const selected = config.provider >= 0 || config.minutes !== 0;
    const icon = config.summaryOnly ? null : row;
    let label = frame.compact || state;
    if (icon && (config.preset === "quota" || selected)) {
        label = config.showPercentage || icon.provider < 0 ? percentage(icon.left) : "";
        if (config.showReset)
            label = [label, resetLabel(icon)].filter(Boolean).join(" · ");
    } else if (!row && selected && !config.summaryOnly && frame.compact)
        label = translate("No plan data");
    if (frame.state === "partial")
        label = "◐ " + label;
    if (config.target !== "@local")
        label = scope + (label ? " · " + label : "");
    const age = frame.observedAt === null ? translate("Age unknown")
        : Math.max(0, Math.floor(Date.now() / 1000) - frame.observedAt) + translate("s old");
    const header = [scope, state, frame.source, age].filter(Boolean).join(" · ");
    const lines = frame.title ? [frame.title] : [];
    if (frame.detail)
        lines.push(frame.detail);
    if (frame.waitPartial)
        lines.push(translate("Waiting counts cover only reporting sources."));
    for (const metric of frame.metrics)
        lines.push(metric.label + "   " + metric.text);
    const windows = row ? [row, ...frame.quotas.filter(item => item !== row)] : frame.quotas;
    const displayed = windows.slice(0, 5);
    const firstQuota = lines.length;
    for (const q of displayed) {
        const duration = q.minutes === 300 ? translate("5 h") : translate("7 days");
        const reset = config.showReset ? resetLabel(q) : "";
        lines.push(q.label + " · " + duration + "   " + percentage(q.left) + " " + translate("left")
            + (q.forecast ? " · " + q.forecast : "")
            + (reset ? " · " + translate("Resets") + " " + reset : ""));
    }
    if (windows.length > 5)
        lines.push(translate("More windows in AgentMeter"));
    if (!frame.compact && frame.state !== "loading")
        lines.push(translate("Check AgentMeter, the selected computer and access."));
    const hide = !!config.hideIdle && frame.idle === true;
    return {icon, label, header, lines, displayed, firstQuota, hide};
}

// St.DrawingArea is native to both shells. Use one unscaled gradient
// across the filled portion even for a nearly exhausted window.
function quotaBar(quota, palette) {
    const area = new St.DrawingArea({width: 88, height: 8});
    area.connect("repaint", actor => {
        const ctx = actor.get_context();
        try {
            const [width, height] = actor.get_surface_size();
            const fill = width * quota.left / 100;
            if (width <= 0 || height <= 0)
                return;
            const fg = actor.get_theme_node().get_foreground_color();
            const h = Math.min(height, 7);
            const y = (height - h) / 2;
            ctx.setSourceRGBA(fg.red / 255, fg.green / 255, fg.blue / 255, 0.18);
            ctx.rectangle(0, y, width, h);
            ctx.fill();
            if (fill === 0)
                return;
            if (palette === 5) {
                ctx.setSourceRGB(fg.red / 255, fg.green / 255, fg.blue / 255);
            } else {
                const brush = new Cairo.LinearGradient(0, 0, fill, 0);
                const stops = colors(quota.provider, palette);
                stops.forEach((hex, i) => {
                    const n = parseInt(hex.slice(1), 16);
                    brush.addColorStopRGB(i / (stops.length - 1),
                        (n >> 16) / 255, (n >> 8 & 255) / 255, (n & 255) / 255);
                });
                ctx.setSource(brush);
            }
            ctx.rectangle(0, y, fill, h);
            ctx.fill();
        } finally {
            ctx.$dispose();
        }
    });
    return area;
}
