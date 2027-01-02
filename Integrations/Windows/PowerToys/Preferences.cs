using Microsoft.CommandPalette.Extensions.Toolkit;
using Windows.Storage;

namespace AgentMeter.PowerToys;

internal sealed class Preferences
{
    internal Settings Menu { get; } = new();
    private readonly ChoiceSetSetting _scope = new("scope", "Computer", "Uses saved AgentMeter reports only.",
        [new("This computer", "local"), new("One managed computer", "machine"), new("Fleet", "fleet")]);
    private readonly TextSetting _machine = new("machine", "Managed computer", "Use a saved Fleet nickname, e.g. builder.", "");
    private readonly ChoiceSetSetting _preset = new("preset", "Summary", "Which readings to emphasize",
        [new("Needs attention", "attention"), new("Plan limits", "quota"), new("Build activity", "build"),
         new("Local AI", "local"), new("Fleet coverage", "fleet")]);
    private readonly ChoiceSetSetting _interval = new("seconds", "Check saved readings", "While the page or a band is in use",
        [new("Every 30 seconds", "30"), new("Every 15 seconds", "15"), new("Every minute", "60")]);
    private readonly ChoiceSetSetting _window = new("window", "Plan band", "Show up to four lowest remaining balances",
        [new("All windows", "0"), new("Five-hour windows", "300"), new("Weekly windows", "10080")]);
    private readonly ChoiceSetSetting _palette = new("palette", "Quota logos", "Color shows the remaining share",
        [new("Brand to black and white", "0"), new("Brand to gray", "1"), new("Mint", "2"), new("Sky", "3"),
         new("Amber", "4"), new("High contrast", "5")]);
    private readonly ToggleSetting _percent = new("percent", "Show percentages", "Turn off to show the forecast when available.", true);
    private const string StorageKey = "AgentMeter.Options.1";
    private readonly bool _persist;
    internal bool StorageIssue { get; private set; }
    private bool _invalid;

    internal Preferences(bool persist)
    {
        _persist = persist;
        Menu.Add(_scope);
        Menu.Add(_machine);
        Menu.Add(_preset);
        Menu.Add(_interval);
        Menu.Add(_window);
        Menu.Add(_palette);
        Menu.Add(_percent);
        if (!persist) return;
        try
        {
            var state = ApplicationData.Current.LocalSettings.Values;
            if (state.TryGetValue(StorageKey, out var saved) && saved is string value) Menu.Update(value);
        }
        catch (Exception)
        {
            // A broken selection must never silently change which computer is displayed.
            _invalid = StorageIssue = true;
        }
    }

    private static int Number(string? value) => int.TryParse(value, out int n) ? n : -1;
    internal Options Current => new(_invalid ? "" : _scope.Value ?? "", _machine.Value?.Trim() ?? "",
        _preset.Value ?? "", Number(_interval.Value), Number(_palette.Value), _percent.Value, Number(_window.Value));

    internal void Save()
    {
        _invalid = false;
        if (!Options.Nickname(_machine.Value?.Trim() ?? "")) _machine.Value = "";
        if (!_persist) return;
        try
        {
            // One small, local preferences record. No snapshots, history or CLI output.
            ApplicationData.Current.LocalSettings.Values[StorageKey] = Menu.ToJson();
            StorageIssue = false;
        }
        catch (Exception) { StorageIssue = true; }
    }
}
