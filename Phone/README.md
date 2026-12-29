# AgentMeter on the phone

See your own AI machines from your phone: what is left of your usage limits, how fast your local models are running,
CPU and memory, active agents, and what the local work would have cost at Claude API prices. iPhone and Android, each
with a Home Screen widget.

<table>
<tr>
<td><img src="docs/iphone-fleet.png" width="300" alt="iPhone screen with fleet totals, limits by machine and four machines, one of them asleep"></td>
<td><img src="docs/iphone-models.png" width="300" alt="iPhone screen with token and agent totals, limits, live local model speeds and savings"></td>
</tr>
<tr>
<td><b>Built-in aggregator.</b> Every machine in your fleet, with a sleeping laptop marked by when it was last seen.</td>
<td><b>Original relay.</b> Live speed and temperature for local models from an AI speed monitor.</td>
</tr>
</table>

*The iPhone app with made-up sample readings.*

Read-only and private. The apps read one JSON document from an address you type in, over HTTPS. There is no account,
no analytics and no other server.

## Built-in aggregator · 0.6

Use [Fleet setup](../FLEET.md) on a desktop or server and paste its private HTTPS URL including the generated path. A single aggregator can collect machines over SSH and keep reporting when a laptop sleeps. It works on a private LAN, VPN or tailnet. No separate Python relay is needed. The dedicated speed monitor integration below remains available through the original relay.

## Original relay · what you need

- A Mac running AgentMeter, for limits, savings, agents and machines.
- An always-on Linux computer that serves the feed, so the phone still gets an answer while the Mac sleeps.
- Optional: [AI speed monitor](https://github.com/abc3-Mac/ai-speed-monitor) on that computer, for live model speeds.
  Without it that card stays empty.
- A private network the phone can join. These steps use [Tailscale](https://tailscale.com). Do not put the feed on a
  public address: it has no login.

## Set up the feed

On the Linux computer (Python 3, no packages):

1. Copy `feed/feed.py` and `feed/feed.env.example` to `~/ai-pocket/`, and rename the second one `feed.env`.
2. Put your user name in `feed/ai-pocket-feed.service`, copy it to `/etc/systemd/system/`, then
   `sudo systemctl enable --now ai-pocket-feed`.
3. Publish it on your private network: `tailscale serve --bg --https=443 http://127.0.0.1:8097`. If another machine
   does the publishing, set `POCKET_BIND` and add that machine to `POCKET_ALLOW`.

On the Mac, open **AgentMeter → Settings → Phone**, enter the Linux computer's SSH alias and choose **Turn on**, or run
`agentmeter phone connect YOUR_SERVER`. AgentMeter then sends its part once a minute over your existing SSH connection.
It is off by default and accepts no connections itself. `agentmeter phone preview` prints exactly what would be sent.
This needs a version newer than 0.5.0. With 0.5.0, run `feed/mac_push.py YOUR_SERVER` every minute instead.

When the Mac sleeps, model speeds stay live and the phone shows when the Mac was last seen. Session titles can reveal
what you are working on, so the phone shows only the tool name unless you include them in the same setting.

Type the address in the app, for example `monitor.example.ts.net`.

## Install on Android

On Android 10 or later, get the signed standalone APK from [AgentMeter mobile downloads](https://kit3713.github.io/AgentMeter/#mobile). Check its SHA-256 against the accompanying checksum, then open the file on your device. This installation is separate from Google Play testing. The [original relay app](https://github.com/abc3-Mac/ai-pocket-monitor/releases/tag/v1.0) is an earlier project.

For iPhone and iPad, open the [AgentMeter invitation](https://testflight.apple.com/join/r7gJ2RHW) with TestFlight installed. TestFlight displays current availability. You can also [build from source](#build-the-apps).

## Private testing

Choose **Explore a sample fleet** on the first screen to use the synthetic snapshot without a server. Exit the demo to enter a private HTTPS address. Do not send a real feed URL to a tester or reviewer. To verify the widget, connect to a test aggregator with sample data.

- **iOS** · With Xcode and XcodeGen installed, run `bash ios/sign-testing.sh TEAM_ID BUNDLE_ID BUILD_NUMBER` from this folder. Use your own team and an app ID you control. Xcode can register the app and widget and update signing profiles. A separate project is created under `build/`. This exports an internal-only TestFlight IPA locally. It never uploads. For a physical device, open the generated project in Xcode and choose your connected phone as the run destination.
- **Android** · The Phone apps workflow builds a separate unsigned APK ending in `.testing` for sideloading and an unsigned AAB ending in `.mobile` for Play. Use a local test key for the APK. For Play, confirm the application ID and sign the AAB with the authorized upload key. Do not reuse a temporary APK test key. Increase the build number for each new store upload.
- **Google Play** · After signing, select the app in [Play Console](https://play.google.com/console/) and use Internal testing. Check the tester list and release details before rolling out. Use an existing upload key for an existing listing. No CI job publishes a phone app.
- **App Store Connect** · Use the same bundle ID as the exported IPA. Upload through Transporter on your Mac only when ready to share an internal build. Choose internal testers under TestFlight after Apple processes the upload. Builds marked for internal testing cannot go to public review.

[Support](https://kit3713.github.io/AgentMeter/support/) · [Privacy](https://kit3713.github.io/AgentMeter/privacy/)

## Build the apps

- **iPhone:** Xcode 27 and [XcodeGen](https://github.com/yonaskolb/XcodeGen). In `ios/project.yml` set your own team and
  bundle identifiers, run `xcodegen generate`, and open the project. `testflight.sh archive` and `testflight.sh upload`
  send a build to TestFlight.
- **Android:** Android SDK 37 and Gradle 9.9. In `android/`, `gradle :app:assembleDebug`. Release builds are unsigned
  unless `~/.config/ai-pocket-android.properties` names a key.

## Tests

`python3 feed/test_feed.py`, `gradle :app:testDebugUnitTest` in `android/`, and the `AIPocket` scheme in Xcode.

`SPEC.md` describes the document and how both apps behave; `sample.json` is an example of it.

## Credits

The Android app was written with Google Antigravity and the rest with Claude. MIT, like the rest of AgentMeter.
