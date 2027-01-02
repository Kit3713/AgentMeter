using Microsoft.CommandPalette.Extensions;
using Microsoft.CommandPalette.Extensions.Toolkit;
using Windows.Foundation;

namespace AgentMeter.PowerToys;

// CmdPal attaches an ItemsChanged handler when a list goes on screen. Keep
// the command IDs stable and stop the reader on the last unsubscribe.
internal sealed partial class LivePage : Page, IListPage
{
    private readonly Lock _gate = new();
    private readonly Action<LivePage, bool> _visibility;
    private readonly Func<long> _epoch;
    private IListItem[] _items = [];
    private IListItem[] _idle = [];
    private long _generation;
    private long? _validUntil;
    private TypedEventHandler<object, IItemsChangedEventArgs>? _listeners;
    public event TypedEventHandler<object, IItemsChangedEventArgs>? ItemsChanged
    {
        add
        {
            lock (_gate)
            {
                bool start = _listeners is null;
                _listeners += value;
                if (start && _listeners is not null) _visibility(this, true);
            }
        }
        remove
        {
            lock (_gate)
            {
                bool active = _listeners is not null;
                _listeners -= value;
                if (active && _listeners is null) _visibility(this, false);
            }
        }
    }

    internal LivePage(string id, string title, IconInfo icon, Action<LivePage, bool> visibility, Func<long> epoch)
    {
        Id = id;
        Title = Name = title;
        Icon = icon;
        _visibility = visibility;
        _epoch = epoch;
    }

    internal void SetIdle(IListItem[] items) => _idle = items;

    internal void Replace(IListItem[] items, long generation, long? validUntil)
    {
        TypedEventHandler<object, IItemsChangedEventArgs>? listeners;
        lock (_gate)
        {
            _items = items;
            _generation = generation;
            _validUntil = validUntil;
            listeners = _listeners;
        }
        if (listeners == null) return;
        var changed = new ItemsChangedEventArgs(items.Length);
        foreach (TypedEventHandler<object, IItemsChangedEventArgs> listener in listeners.GetInvocationList())
        {
            try { listener(this, changed); }
            catch (Exception) { ItemsChanged -= listener; }
        }
    }

    public IListItem[] GetItems()
    {
        lock (_gate)
        {
            if (_generation != _epoch() || _validUntil <= DateTimeOffset.UtcNow.ToUnixTimeSeconds())
                return _idle;
            return _items;
        }
    }
    public string PlaceholderText => "Filter readings";
    public string SearchText { get; set; } = "";
    public bool ShowDetails => false;
    public bool HasMoreItems => false;
    public IFilters? Filters => null;
    public IGridProperties? GridProperties => null;
    public ICommandItem? EmptyContent => null;
    public void LoadMore() { }
}

internal sealed partial class MeterProvider : CommandProvider
{
    internal const string ProviderId = "io.github.kit3713.agentmeter";
    private readonly Lock _gate = new();
    private readonly HashSet<LivePage> _visible = [];
    private readonly Preferences _preferences;
    private readonly MeterFeed _feed;
    private readonly QuotaIcons _icons = new();
    private readonly LivePage _details, _summary, _plans;
    private readonly CommandItem _main;
    private readonly ICommandItem[] _bands;
    private readonly ICommand _refresh;
    private bool _closed;
    private long _epoch = 1;
    private long Generation() => Volatile.Read(ref _epoch);

    internal MeterProvider(MeterFeed.Source? source = null, bool persist = true)
    {
        Id = ProviderId;
        DisplayName = "AgentMeter";
        Icon = IconHelpers.FromRelativePath(@"Assets\AgentMeter.png");
        _preferences = new(persist);
        Settings = _preferences.Menu;
        _preferences.Menu.SettingsChanged += PreferencesChanged;
        _feed = new MeterFeed(Present, source);
        _details = new(ProviderId + ".details", "AgentMeter", Icon, Visibility, Generation);
        _summary = new(ProviderId + ".summary", "AgentMeter summary", Icon, Visibility, Generation);
        _plans = new(ProviderId + ".plans", "AgentMeter plan limits", Icon, Visibility, Generation);
        _refresh = new AnonymousCommand(Refresh)
        {
            Id = ProviderId + ".refresh", Name = "Refresh saved readings",
            Result = CommandResult.KeepOpen(), Icon = Icon
        };
        _main = new CommandItem(_details) { Title = DisplayName, Icon = Icon, MoreCommands = MenuActions() };
        _bands = [Band(_summary), Band(_plans)];
        _details.SetIdle([new ListItem(_refresh), SettingsRow()]);
        _summary.SetIdle([Button("AgentMeter", "Checking saved readings…", Icon)]);
        _plans.SetIdle([Button("Plans", "Checking saved readings…", Icon)]);
    }

    private CommandItem Band(LivePage page) =>
        new(page) { Title = page.Name, Icon = Icon, MoreCommands = MenuActions() };

    private IContextItem[] MenuActions() =>
        [new CommandContextItem(_refresh), new CommandContextItem(_preferences.Menu.SettingsPage)];

    private ListItem SettingsRow() => new(_preferences.Menu.SettingsPage)
    {
        Title = "AgentMeter display settings",
        Subtitle = _preferences.StorageIssue ? "Settings could not be saved. Review the selected computer."
            : "Computer, preset, refresh interval and quota logos"
    };

    private ListItem Button(string title, string subtitle, IconInfo icon) =>
        new(_details) { Title = title, Subtitle = subtitle, Icon = icon, MoreCommands = MenuActions() };

    public override ICommandItem[] TopLevelCommands() => [_main];
    public override ICommandItem[] GetDockBands() => _bands;
    public override ICommandItem? GetCommandItem(string id) =>
        _main.Command?.Id == id ? _main : _bands.FirstOrDefault(b => b.Command?.Id == id);
    public override ICommand? GetCommand(string id) => GetCommandItem(id)?.Command;

    private void Visibility(LivePage page, bool active)
    {
        lock (_gate)
        {
            if (_closed) return;
            if (active)
            {
                if (_visible.Add(page) && _visible.Count == 1) _ = _feed.Restart(_preferences.Current);
            }
            else if (_visible.Remove(page) && _visible.Count == 0)
            {
                Interlocked.Increment(ref _epoch);
                _ = _feed.Restart(null);
            }
        }
    }

    private void Refresh()
    {
        lock (_gate)
        {
            Interlocked.Increment(ref _epoch);
            if (!_closed && _visible.Count != 0) _ = _feed.Restart(_preferences.Current);
        }
    }

    private void PreferencesChanged(object sender, Settings settings)
    {
        _preferences.Save();
        Refresh();
    }

    private async Task Present(Options options, Reading reading)
    {
        long epoch = Generation();
        bool Eligible()
        {
            lock (_gate) return !_closed && epoch == Generation() && _visible.Count > 0 && _preferences.Current == options;
        }
        if (!Eligible()) return;
        if (reading.Expires is null) _icons.Clear();
        var art = new Dictionary<Quota, IconInfo>();
        foreach (Quota plan in reading.Quotas)
        {
            if (!Eligible()) return;
            art[plan] = await _icons.Get(plan, options.Palette, Icon);
        }
        if (!Eligible()) return;
        var now = DateTimeOffset.UtcNow.ToUnixTimeSeconds();
        if (reading.Expires <= now) reading = reading.Expired;
        string context = reading.Context(options, now);
        string title = options.Scope == "local" ? reading.Compact : $"{options.Label} · {reading.Compact}";
        string note = reading.Detail.Length > 0 ? context + " · " + reading.Detail : context;
        _summary.Replace([Button(title, note, Icon)], epoch, reading.Expires);
        var balances = new List<IListItem>();
        foreach (Quota plan in reading.DockQuotas(options))
        {
            string label = options.Percent ? $"{plan.Period} {plan.Percent}"
                : plan.Forecast is string eta ? $"{plan.Period} {eta}" : plan.Period;
            if (plan.Remaining <= 10) label = "! " + label;
            string detail = plan.Forecast is string text ? $"{plan.Caption} · {text}" : plan.Caption;
            balances.Add(Button(label, $"{detail} · {context}", art[plan]));
        }
        if (balances.Count == 0)
        {
            string reason = reading.Expires is null ? reading.Compact : "No matching plan window";
            balances.Add(Button("Plans · " + reason, context, Icon));
        }
        _plans.Replace(balances.ToArray(), epoch, reading.Expires);

        List<IListItem> rows = [new ListItem(new NoOpCommand()) { Title = reading.Title, Subtitle = note, Icon = Icon }];
        foreach (var metric in reading.Metrics)
        {
            rows.Add(new ListItem(new NoOpCommand())
            {
                Title = $"{metric.Label} · {metric.Text}", Subtitle = context, Section = "Saved readings"
            });
        }
        foreach (var plan in reading.Quotas)
        {
            var reset = DateTimeOffset.FromUnixTimeSeconds(plan.Reset).ToLocalTime();
            rows.Add(new ListItem(new NoOpCommand())
            {
                Icon = art[plan], Title = plan.Caption,
                Subtitle = (plan.Forecast is string estimate ? $"{estimate} · " : "") + $"Reset {reset:g} · {context}",
                Section = "Plan windows"
            });
        }
        rows.Add(new ListItem(_refresh) { Title = _refresh.Name, Subtitle = "Reads the cache. Does not contact a reporter." });
        rows.Add(SettingsRow());
        _details.Replace(rows.ToArray(), epoch, reading.Expires);
    }

    public override void Dispose()
    {
        lock (_gate)
        {
            if (_closed) return;
            _closed = true;
            Interlocked.Increment(ref _epoch);
            _visible.Clear();
            _preferences.Menu.SettingsChanged -= PreferencesChanged;
            _feed.Dispose();
        }
        base.Dispose();
    }
}
