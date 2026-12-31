# Find nearby AgentMeter reporters

Use **Fleet → Find nearby reporters** in the Qt dashboard, or opt in to **Find nearby reporters with Bonjour** in the Mac dashboard. The Mac browser follows announcements while the page is open. The Qt button requests one short browse. On a trusted private network either CLI can run the same one-shot request.

```sh
agentmeter discover --seconds 3 --json
```

This action asks the local DNS-SD service for `_agentmeter._tcp.local.` announcements. Three seconds is the default. The CLI accepts one through five seconds. An operating system can request local network permission. A browser looks only for advertised AgentMeter names on the current link. It does not resolve addresses, probe ports or fetch reports. Normal history and Fleet queries do not start a browse.

## Read the result

| State | Meaning |
|---|---|
| `available` | The browse ran. An empty list means no matching names were observed during this window. |
| `partial` | A time, output or name limit prevented a complete result. |
| `denied` | The operating system reported a permission denial. |
| `unavailable` | A required service was missing, stopped, or unable to complete the request. |

Names are **unverified hints**. A nearby machine can advertise any valid alias. The command returns at most 64 distinct names and always reports `trusted: false`. Confirm each computer independently, then use [Fleet setup](../FLEET.md) with an existing trusted connection or dedicated shared folder. Discovery never creates registrations, starts monitoring, changes permissions or adds names to usage totals.

## Platform support

- **macOS** uses [Bonjour](https://developer.apple.com/documentation/foundation/netservicebrowser). The existing Mac `report --announce` option advertises an alias while periodic reporting is active. It opens no metrics or management endpoint.
- **Windows** uses [Windows DNS-SD](https://learn.microsoft.com/en-us/windows/win32/api/windns/nf-windns-dnsservicebrowse). The adapter reads only AgentMeter service pointers and [cancels its browse](https://learn.microsoft.com/en-us/windows/win32/api/windns/nf-windns-dnsservicebrowsecancel) after the requested window.
- **Linux** uses the optional system [Avahi browser](https://github.com/avahi/avahi/blob/master/man/avahi-browse.1.xml.in) at `/usr/bin/avahi-browse`. The daemon and tool must be available. AgentMeter does not install or start them. Linux and Windows can find a Mac advertisement without publishing one themselves.

Multicast discovery can be unavailable across VPNs, routed networks or Wi-Fi networks with client isolation. An empty result says nothing about a computer's health. Keep using explicit SSH aliases or [shared-folder reports](../docs/machine-reports.md#shared-folders-on-all-platforms) when discovery cannot reach a reporter.

The portable tests replay synthetic announcements, removals, duplicate routes, invalid names and platform failures. The isolated profile disables live browsing. These checks do not establish network availability or verify OS permission prompts.
