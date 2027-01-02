using AgentMeter.PowerToys;

namespace AgentMeter.Widgets;

// One host-owned instance. No callback objects survive the COM call.
// Epoch checks invalidate late completions after a scope change or removal.
internal sealed class Pin : IDisposable
{
    private readonly object gate = new();
    private readonly Func<Settings, CancellationToken, Task<Reading>> query;
    private readonly Action<Card> send;
    private readonly TimeProvider clock;
    private readonly Panel panel;
    private Settings? settings;
    private Layout layout;
    private int page;
    private long epoch;
    private bool editing, active, deleted;
    private CancellationTokenSource? pending;
    private ITimer? expiry;
    private Reading? reading;

    internal Pin(Panel panel, string? customState, Layout layout, Action<Card> send,
        Func<Settings, CancellationToken, Task<Reading>> query, TimeProvider? clock = null)
    {
        this.panel = panel;
        this.layout = layout;
        this.send = send;
        this.query = query;
        this.clock = clock ?? TimeProvider.System;
        settings = Settings.Read(panel, customState, saved: true);
    }

    internal Task Pending { get; private set; } = Task.CompletedTask;
    internal bool Active { get { lock (gate) return active; } }
    private long Now => clock.GetUtcNow().ToUnixTimeSeconds();

    private void Clear()
    {
        ++epoch;
        pending?.Cancel();
        pending = null;
        expiry?.Dispose();
        expiry = null;
        reading = null;
        page = 0;
    }

    private void Render(bool invalid = false)
    {
        if (deleted) return;
        try
        {
            if (editing)
            {
                send(Cards.Configure(panel, settings, invalid));
                return;
            }
            if (settings == null) { send(Cards.Welcome(panel)); return; }
            var snapshot = reading ?? (active ? Reading.Checking : Reading.Empty("paused", "Paused"));
            try { send(Cards.Show(settings, snapshot, layout, Now, page)); }
            catch (Exception)
            {
                // Image support varies by host. Keep the same labeled values.
                send(Cards.Show(settings, snapshot, layout, Now, page, images: false));
            }
        }
        catch (Exception)
        {
            // A removed widget or unavailable host must not trigger a retry
            // loop. Never copy provider exceptions into a card or log.
            if (settings != null && !editing)
                try { send(Cards.Show(settings, Reading.Unavailable, layout, Now)); } catch (Exception) { }
        }
    }

    private void Refresh()
    {
        Clear();
        Render();
        if (!active || editing || settings is not { } selected || deleted) return;
        long ticket = epoch;
        var source = pending = new CancellationTokenSource();
        Pending = Task.Run(async () =>
        {
            try
            {
                Reading answer;
                try { answer = await query(selected, source.Token).ConfigureAwait(false); }
                catch (Exception) { answer = Reading.Unavailable; }
                lock (gate)
                {
                    if (ticket != epoch || !active || deleted || source.IsCancellationRequested) return;
                    pending = null;
                    if (answer.Expires is long until)
                    {
                        var duration = DateTimeOffset.FromUnixTimeSeconds(until) - clock.GetUtcNow();
                        if (duration <= TimeSpan.Zero || duration > TimeSpan.FromDays(7)) answer = answer.Expired;
                        else expiry = clock.CreateTimer(_ => Expire(ticket), null, duration, Timeout.InfiniteTimeSpan);
                    }
                    reading = answer;
                    Render();
                }
            }
            finally { source.Dispose(); }
        });
    }

    // A single invalidation at the CLI's deadline. It never starts a reader.
    private void Expire(long ticket)
    {
        lock (gate)
        {
            if (ticket != epoch || deleted || reading == null) return;
            var expired = reading.Expired;
            Clear();
            reading = expired;
            Render();
        }
    }

    internal void Activate(Layout size)
    {
        lock (gate)
        {
            if (deleted) return;
            bool resume = !active;
            active = true;
            bool resized = layout != size;
            if (resized) { layout = size; page = 0; }
            if (resume) Refresh();
            else if (resized) Render();
        }
    }

    internal void Resize(Layout size)
    {
        lock (gate)
        {
            if (deleted || layout == size) return;
            layout = size;
            page = 0;
            if (active) Render();
        }
    }

    internal void Act(string verb, string? data = null)
    {
        lock (gate)
        {
            if (deleted) return;
            switch (verb)
            {
                case "local" or "fleet" when settings == null && !editing:
                    settings = Settings.Quick(panel, verb == "fleet");
                    active = true;
                    Refresh();
                    break;
                case "edit":
                    Clear();
                    active = editing = true;
                    Render();
                    break;
                case "stop":
                    Clear();
                    settings = null;
                    editing = false;
                    Render();
                    break;
                case "save" when editing:
                    var selection = Settings.Read(panel, data, saved: false);
                    if (selection == null) { Render(invalid: true); return; }
                    settings = selection;
                    active = true;
                    editing = false;
                    Refresh();
                    break;
                case "refresh" when settings != null && !editing && pending == null:
                    active = true;
                    Refresh();
                    break;
                case "next" when active && panel == Panel.Plans && !editing && reading != null:
                    int count = Cards.PageSize(layout);
                    page = (page + 1) * count < reading.Quotas.Length ? page + 1 : 0;
                    Render();
                    break;
            }
        }
    }

    internal void Deactivate()
    {
        lock (gate)
        {
            if (deleted || !active) return;
            active = false;
            Clear();
            // Do not leave measurements behind in a suspended host.
            if (!editing && settings != null) Render();
        }
    }

    public void Dispose()
    {
        lock (gate)
        {
            deleted = true;
            active = false;
            settings = null;
            Clear();
        }
    }
}
