# Using AgentMeter with accessibility features

Open **Settings → Accessibility** or choose **Accessibility** from the computer menu. You can stay on the computer you’re reviewing. These preferences belong to the person viewing the dashboard. They apply to local and Fleet views on this device and leave the selected computer’s settings unchanged.

| Desktop | Open accessibility settings | Apply changes |
| --- | --- | --- |
| macOS | Press **Command–Option–A** or choose **AgentMeter → Accessibility** | Changes apply immediately. Choose **Done** to close the sheet. |
| Windows and Linux | Press **Ctrl+Alt+A** or choose **Accessibility** from the computer menu | Choose **Save**. **Cancel** keeps the previous settings. |

On Mac, the **AgentMeter → Accessibility** menu also works during initial setup, before choosing data sources.

## Adjust the dashboard

| Setting | What changes |
| --- | --- |
| **Text size** | Choose **Default**, **115%** or **130%**. At larger sizes you may need to scroll to reach all columns or controls. |
| **Increase contrast** | Strengthens the contrast of dashboard text and controls. |
| **Reduce motion** | Limits interface animations and transitions. |
| **Show chart values** | Keeps readings such as the latest value or peak visible on supported charts without hovering. |
| **Quiet live updates** | Spaces routine dashboard updates about 30 seconds apart. Monitoring, alert delivery and expiry checks continue. The time beside the reading tells you when it was collected. |

Choose **Restore accessibility defaults** to reset these five preferences. This leaves your operating system’s accessibility settings, monitoring schedule and Fleet permissions in place. Native menus, system prompts and compact desktop panels can use different sizing from the main dashboard.

## Menu and panel readings in 0.9.7

Enable percentages for a numerical alternative to the colored logo. Use **High contrast** or a grayscale depleted sector if provider colors are hard to distinguish. Missing or stale readings have their own state. On Mac a widget can have its own background and percentage setting. System tint may replace the app’s colors. A screen reader can still announce the numerical reading when the visual percentage is hidden.

Open the menu’s Quick view or the tray panel to check the source and age. Use **Presentation mode** to hide app-managed exterior readings. On Mac press **Command–Option–P** while AgentMeter is active. The dashboard and independent shell integrations stay visible if open. [Widget controls and OS limits](docs/widgets.md)

## Read a report with the keyboard

Use **Tab** and **Shift+Tab** to move between controls. On a Mac, you may need to enable **Keyboard navigation** in **System Settings → Keyboard**. [Apple’s keyboard navigation guide](https://support.apple.com/guide/mac-help/mchlc06d1059/mac) explains the options. Use **Space** to activate a focused button. Use the computer menu to check the selected host and whether its report is current.

- **Plans.** Choose an account and allowance, then open **History & changes**. Switch between dates and weekdays. A measured zero means the recorded percentage stayed flat. **Unobserved** means there were no comparable readings. Check the coverage before comparing dates.
- **Charts.** Use the left and right arrows on a focused timeline. On the Mac, press **Return** to inspect a sample where supported. When a chart has a table, select a row to read the values with their headings. Windows and Linux also offer **F2** on supported table cells. **Escape** clears a selection on supported charts.
- **Power.** Check the source, time and coverage alongside each value. Watts describe power. Watt-hours describe energy over a period. Missing readings can appear as a dash.
- **Timers.** Open **Timers** to review active and expired entries even if notifications are off. Check the computer, timer name or ID, threshold and unit before confirming a change.

For a text-only view, try `agentmeter quotas --account KEY --explain` with your account key, `agentmeter days --days 7` or `agentmeter storage`. Use `agentmeter help` to explore other reports.

## Screen readers and verification

The desktop clients include accessible control names, keyboard actions and text alternatives for several charts. Automated checks exercise selected labels, keyboard actions, layout calculations and report values. **End-to-end screen reader support remains unverified.** Custom charts, changing countdowns, focus after a refresh and large text in compact windows need hands-on checks.

The proposed 0.9.1 checks use [VoiceOver on Mac](https://support.apple.com/guide/voiceover/welcome/mac), [Narrator on Windows](https://support.microsoft.com/en-us/accessibility/windows/narrator/complete-guide-to-narrator) and [Orca on Linux](https://help.gnome.org/orca/introduction.html).

- [ ] Open settings, change all five options, restart and restore defaults using only the keyboard.
- [ ] Switch between this computer, a managed computer and an offline report. Verify the name, age, access and selected row are announced and focus returns to the right control.
- [ ] Read two accounts, a date, a weekday and a missing interval. Verify each spoken number has the right heading, scope and unit.
- [ ] Inspect usage, power and storage at 130% in a narrow window. Verify values remain available without color or a pointer.
- [ ] Review a timer in quiet mode. Check that an expiry is discoverable, a countdown does not interrupt every second and a canceled review makes no change.

## Report a barrier

[Open an issue](https://github.com/Kit3713/AgentMeter/issues/new/choose) with the app version, operating system, assistive technology, display scale, steps, expected behavior and what you saw or heard. Mention whether you were viewing this computer or a Fleet report. Use invented examples. Omit names, machine IDs, prompts, paths, credentials and unredacted screenshots. Use [private reporting](SECURITY.md) for sensitive issues.
