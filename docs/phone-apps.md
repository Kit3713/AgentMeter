# Connect an iPhone or Android device

[AgentMeter](../README.md) · [Guides](../README.md#guides) · [How we measure](measurement-audit.md)

[Mobile downloads](https://kit3713.github.io/AgentMeter/#mobile) · [Private aggregator guide](../FLEET.md) · [Build the clients](../Phone/README.md)

Check on your AI machines when you are away from them. The [iPhone and Android companions](../Phone/README.md) show these readings.

- What is left of your Claude Code, Codex and other limits, and when each window starts again.
- Tokens today and the estimated number of active agents.
- CPU, memory and last-seen time for each machine.
- What local model usage would have cost at Claude API prices.
- Live tokens per second and graphics temperature for local models, with the original relay.

Each app has a Home Screen widget. The apps only read. They connect to your own address and nothing else, with no account and no analytics.

<table>
<tr>
<td><img src="../Phone/docs/iphone-fleet.png" width="300" alt="iPhone screen with fleet totals, limits by machine and four machines, one of them asleep"></td>
<td><img src="../Phone/docs/iphone-models.png" width="300" alt="iPhone screen with token and agent totals, limits, live local model speeds and savings"></td>
</tr>
<tr>
<td><b>Built-in aggregator.</b> Every machine in your fleet, with a sleeping laptop marked by when it was last seen.</td>
<td><b>Original relay.</b> Live speed and temperature for local models from an AI speed monitor.</td>
</tr>
</table>

*The iPhone companion showing the private aggregator and model speeds with demonstration data.*

**Try the mobile beta.** The [mobile downloads page](https://kit3713.github.io/AgentMeter/#mobile) links to the signed standalone Android APK, the Android tester group and the [TestFlight invitation](https://testflight.apple.com/join/r7gJ2RHW). Check availability on your device. Installing the APK does not enroll you in Google Play testing. You can also [build either app from source](../Phone/README.md#build-the-apps).

**Connect it.** Both apps read one private HTTPS feed. On a Mac, Windows computer or Linux server, enable the [built-in aggregator](../FLEET.md#private-phone-connection) for fleet totals, individual machines, limits and savings. The aggregator listens only on loopback. Configure a private HTTPS proxy to reach it from the phone. Keep the full address private.

The original relay supports dedicated local model speed readings. Use **Settings → Phone** on Mac or `agentmeter phone connect HOST` to send readings to that relay over SSH. This separate option leaves session titles out by default.
