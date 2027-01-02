using System.Runtime.InteropServices;
using AgentMeter.WindowsOutside;
using Microsoft.Windows.Widgets;
using Microsoft.Windows.Widgets.Providers;

namespace AgentMeter.Widgets;

// Callback arguments are WinRT objects with callback-only lifetimes. Copy the
// closed selectors immediately. Only the pin ID reaches later host updates.
[ComVisible(true)]
internal sealed partial class Provider : IWidgetProvider, IWidgetProvider2
{
    private readonly Server server;
    internal Provider(Server server) => this.server = server;

    public void CreateWidget(WidgetContext context) => Dispatch(context, "create");
    public void Activate(WidgetContext context) => Dispatch(context, "activate");
    public void Deactivate(string widgetId) => server.Remove(widgetId, deleted: false);
    public void DeleteWidget(string widgetId, string customState) => server.Remove(widgetId, deleted: true);

    public void OnActionInvoked(WidgetActionInvokedArgs args)
    {
        string verb = args.Verb;
        if (verb is "edit" or "save" or "next" or "stop" or "refresh" or "local" or "fleet")
            Dispatch(args.WidgetContext, verb, verb == "save" ? args.Data : null);
    }

    public void OnWidgetContextChanged(WidgetContextChangedArgs args) =>
        Dispatch(args.WidgetContext, "resize");

    public void OnCustomizationRequested(WidgetCustomizationRequestedArgs args) =>
        Dispatch(args.WidgetContext, "edit");

    private void Dispatch(WidgetContext context, string verb, string? input = null)
    {
        try
        {
            Panel? kind = context.DefinitionId switch {
                Settings.OverviewId => Panel.Overview,
                Settings.PlansId => Panel.Plans,
                _ => null
            };
            if (kind == null || context.Size is not (WidgetSize.Medium or WidgetSize.Large)) return;
            var size = context.Size == WidgetSize.Large ? Layout.Large : Layout.Medium;
            server.Dispatch(context.Id, kind.Value, size, verb, input);
        }
        catch (Exception) { /* An invalid or retired context grants no access. */ }
    }
}

internal sealed class Server : IDisposable
{
    private readonly object gate = new();
    private readonly Dictionary<string, Pin> pins = new(StringComparer.Ordinal);
    private readonly ManualResetEventSlim finished = new();
    private readonly Timer idle;
    private int locks;
    private bool stopping;

    internal Server() => idle = new(_ => StopIfIdle(), null, TimeSpan.FromSeconds(30), Timeout.InfiniteTimeSpan);
    internal void Wait() => finished.Wait();

    private void Schedule()
    {
        bool busy = locks > 0 || pins.Values.Any(pin => pin.Active);
        idle.Change(busy ? Timeout.InfiniteTimeSpan : TimeSpan.FromSeconds(15), Timeout.InfiniteTimeSpan);
    }

    private void StopIfIdle()
    {
        lock (gate)
        {
            if (stopping || locks != 0 || pins.Values.Any(pin => pin.Active)) return;
            stopping = true;
            finished.Set();
        }
    }

    internal void Lock(bool hold)
    {
        lock (gate)
        {
            if (stopping) return;
            if (hold) ++locks;
            else if (locks > 0) --locks;
            Schedule();
        }
    }

    private static void Send(string id, Card card)
    {
        var update = new WidgetUpdateRequestOptions(id)
        {
            Template = card.Template,
            Data = card.Data,
            CustomState = card.CustomState
        };
        WidgetManager.GetDefault().UpdateWidget(update);
    }

    internal void Dispatch(string id, Panel panel, Layout size, string verb, string? input)
    {
        if (id.Length is 0 or > 256 || verb is not ("create" or "activate" or "resize" or "edit" or "save"
            or "next" or "stop" or "refresh" or "local" or "fleet")) return;
        lock (gate)
        {
            if (stopping) return;
            if (!pins.TryGetValue(id, out var pin))
            {
                if (pins.Count >= 32) return;
                // Restore only this instance. Invalid state returns to the
                // permission form instead of silently selecting this PC.
                string? state = null;
                if (verb != "create")
                {
                    var saved = WidgetManager.GetDefault().GetWidgetInfo(id);
                    if (saved == null || saved.WidgetContext.Id != id ||
                        saved.WidgetContext.DefinitionId != (panel == Panel.Plans ? Settings.PlansId : Settings.OverviewId)) return;
                    state = saved.CustomState;
                }
                pins[id] = pin = new(panel, state, size, card => Send(id, card),
                    (s, cancellation) => Snapshot.ReadAsync(s.Options, cancellation));
            }
            switch (verb)
            {
                case "create": case "activate": pin.Activate(size); break;
                case "resize": pin.Resize(size); break;
                default: pin.Act(verb, input); break;
            }
            Schedule();
        }
    }

    internal void Remove(string id, bool deleted)
    {
        lock (gate)
        {
            if (stopping || !pins.TryGetValue(id, out var pin)) return;
            if (deleted) { pins.Remove(id); pin.Dispose(); }
            else pin.Deactivate();
            Schedule();
        }
    }

    public void Dispose()
    {
        lock (gate)
        {
            stopping = true;
            idle.Dispose();
            foreach (var pin in pins.Values) pin.Dispose();
            pins.Clear();
            finished.Dispose();
        }
    }
}
