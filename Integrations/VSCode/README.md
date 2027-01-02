# AgentMeter Status for VS Code

Read AgentMeter's saved activity in the editor. Click the pulse in the status bar to check waiting agents, current plan allowances, timers, build activity and local AI. You can pin the computer running VS Code, a computer already reporting to AgentMeter, or the whole Fleet.

Install AgentMeter 0.9.7 or newer on the computer running desktop VS Code. In **Extensions**, choose **Install from VSIX…**, select the AgentMeter package and open a trusted window. Click **AgentMeter off** and choose **Enable saved readings**. You can also run **AgentMeter: Show Saved Readings** in the Command Palette.

The extension opens a read-only CLI stream while this window has focus. Reading starts only after you enable it. The CLI stays on the editor's computer, including when you open an SSH or container workspace. No setup commands, credentials, telemetry, private alerts, or workspace scripts are involved.

Use **Change computer** and **Change preset** in the picker to switch reports. **Customize status bar** adjusts the text, color and interval. **Turn off readings** stops the stream. Missing or expired evidence stays visibly unavailable.

[Supported installations, Fleet behavior, troubleshooting and building from source](https://github.com/Kit3713/AgentMeter/blob/main/docs/vscode.md)
