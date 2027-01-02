# AgentMeter website

The public product site is a static bundle. It includes an interactive demo with synthetic data, desktop, CLI and agent plugin downloads, [six guides](guides.html), [How we measure](measurements.html), [security](security.html), [support](support.html) and [privacy](privacy.html). It needs no database, application service, API keys or analytics. Build from the repository root so the builder can use the shared app artwork, screenshots and licenses.

**Only publish the website.** Keep the fleet aggregator, mobile feed and SSH access private. Do not mount your home directory, user logs or the repository in the web container. Use a dedicated hostname with the site at its root.

[Desktop preview](preview.webp) · [Mobile preview](mobile.webp)

## Widget gallery

The quota demo uses fixed, synthetic spending rates. It compares the balance divided by the sample rate against the sample time to reset. Current, unknown and stale are distinct states. Half and double speed change this illustration only. The product uses its [observed pace and personal history](../docs/plan-forecasts.md).

The Mac style selector loads six synthetic SwiftUI renders from the [Apple fixture](../Integrations/Apple/check.py) on demand. Use the medium previews from the fixture and keep the dimensions at 676 by 316. Controls and assets are exercised both at the site root and in a project subdirectory.

The gallery and access controls use the version in [release.mjs](release.mjs). Before 0.9.7, examples are labeled as a preview and downloads point to the current release. Once the published downloads are verified and that module is updated, the gallery switches to the public version and links to its tagged guides. Source and test packages for Windows Widgets and PowerToys still require a trusted publisher.

The [gallery](widgets.html) distinguishes offscreen 0.9.7 captures with synthetic data from the illustrative examples and current desktop panels. The interactive example reads fixed values in [widgets.mjs](widgets.mjs). It never discovers an installation or opens a connection. The CLI form assembles fixed options in the browser. Only its Copy button writes to the clipboard. Keep the static examples useful when scripts are disabled.

Run `node website/render-widgets.mjs` from the repository root with Node 24 or later and a C compiler after changes to [the shared renderer](../SharedCore/QuotaMark.c). This optional maintainer task produces [the quota icon sheet](static/widgets/marks.png) without launching the app. The columns are Codex, Claude, AG Gemini and AG Claude/GPT. Each palette has full and empty rows followed by two shared rows for missing and stale observations. The browser clips the two native layers at the selected angle. Their edge smoothing can differ from a native render at small sizes. Keep the [LobeHub MIT license](../Logos/LICENSE) with the artwork.

The [home illustration](static/widgets/preview.webp) and [sharing card](static/widgets/share.png) place the real in-memory Mac menu artwork and pinned panel on an illustrated desktop. The lighter Mac panel, Qt panels, Linux QML view and SwiftUI view are offscreen renders. They demonstrate component appearance and cannot establish installation, signing, OS registration or the delivery of a notification. The page loads companion guide links only when those files are present.

Use only synthetic fixtures. To refresh the cards after a normal root build, run the following commands with the same Playwright and Chrome setup as the browser tests. The optional conversion uses cwebp.

```sh
node website/build.mjs
node website/render-widget-card.mjs
cwebp -quiet -q 94 website/previews/widgets/preview.png -o website/previews/widgets/preview.webp
```

Review the two exports in `website/previews/widgets/` before replacing `website/static/widgets/share.png` and `website/static/widgets/preview.webp`. Check the gallery, card caption, README and setup links together before changing preview labels.

## GitHub Pages

[The public website](https://kit3713.github.io/AgentMeter/) updates from main after the website workflow passes. The project build uses `SITE_BASE=/AgentMeter node website/build.mjs` and `node --test website/pages-test.mjs`. Only that build uses the repository path. The standalone artifact and container serve from the domain root. Pages does not apply the Cloudflare-specific `_headers` file.

## Measurements and installation

The dedicated [measurement page](measurements.html) describes the evidence behind the dashboard. The coverage control replays one illustrative hour with fixed system and AI watts. It leaves the missing span blank and withholds energy at zero minutes. Test the keyboard at 0, 40 and 60 minutes. Use the [versioned definitions](../docs/measurement-audit.md) when changing examples. Installation commands must reference a published release and verified package definitions.

## Search, sharing and examples

The [security page](security.html) compares two fixed outcomes from [the offline replay](../Tests/ObserverScenarios.swift). The checkbox works without JavaScript. Keep the invented readings, platform limits and test links consistent with [the monitoring guide](../docs/behavior-monitoring.md). The demo cannot observe the visitor’s computer.

The pages include the complete articles before JavaScript runs. The plan guide replays three saved outcomes from [the Tuesday fixture](../Tests/Portable/QuotaPatternTests.swift). The home page uses simulated machines. No graph starts a download, contacts a provider or asks a visitor for an account.

- [Guide routes](guides.mjs) define each article title, summary, sample screenshot and related reading. Put the article in `website/guides/`. Use confirmed product behavior and concrete examples. Verify terminal commands against the release tag.
- [Search metadata](search.mjs) supplies canonical URLs, a sitemap, breadcrumb navigation, structured data and a local 1200 × 630 sharing card. Share the canonical links. The project describes the code and free download without publishing invented ratings. See [Google’s software listing requirements](https://developers.google.com/search/docs/appearance/structured-data/software-app).
- The default canonical origin is [the published project](https://kit3713.github.io/AgentMeter/). Set `SITE_URL` to the full public HTTPS address with a trailing slash when building for a different public address. Keep `SITE_BASE` for where the paths will be served. Publish the sitemap at that same address. Do not advertise a preview as the canonical site.
- [Robots rules live at the host root](https://developers.google.com/crawling/docs/robots-txt/create-robots-txt). The standalone build supplies an allow rule and a sitemap link. A GitHub project under `/AgentMeter/` cannot set host-wide rules, so its build links [the sitemap](https://kit3713.github.io/AgentMeter/sitemap.xml) directly. Check the host root separately when troubleshooting crawlers.
- The [Google Search guide](https://developers.google.com/search/docs/fundamentals/ai-optimization-guide) recommends useful original material and ordinary crawlable links. [OpenAI documents](https://developers.openai.com/api/docs/bots) separate controls for search and model training. Check a host’s rules for OAI-SearchBot when moving domains. Visibility and ranking depend on the search service.
- The [plain-text index](https://kit3713.github.io/AgentMeter/llms.txt) links to public instructions. Its [format](https://llmstxt.org/) works under a project path. The [AI catalog](https://kit3713.github.io/AgentMeter/ai-catalog.json) uses the [resource discovery link](https://agenticresourcediscovery.org/spec/) to describe the released plugin ZIP and the local MCP package in [server.json](../server.json). The server stays local to the person who installs it. Never publish a reporter address or an MCP endpoint here.
- Use the synthetic desktop previews to refresh `static/examples/` when relevant controls change. Capture the sample home page for `preview.webp`, `mobile.webp` and `static/share.png`. Never use a personal screenshot.

## Mobile testing

The [mobile section](https://kit3713.github.io/AgentMeter/#mobile) tracks a separate Android prerelease with its signed APK and checksums. Update `androidTag`, `apkName` and the visible build numbers together. In `release.mjs`, set `testFlight` to the invitation from the external group. Keep `testFlightApproved` false until Apple approves the build and the public link accepts testers. The [Android signup section](https://kit3713.github.io/AgentMeter/#play-test) links to the volunteer group. Keep the member list and posting restricted to the owner. Set `closedTest` only after a member can opt in to the closed track through Google Play. Group membership and standalone APK installs do not count toward the 12 testers. When open testing is live, move the opt-in URL to `playTest` and clear `closedTest` to retire recruitment. Private tester links, store administration URLs, upload bundles, keys and review contact details do not belong on the site.

## Self-host with Cloudflare Tunnel

For a connector running directly on the same machine, use Docker Compose v2.

```sh
git clone https://github.com/Kit3713/AgentMeter.git
cd AgentMeter
docker compose -f website/compose.yaml up -d --build --wait
curl -I http://127.0.0.1:8787/
```

1. Confirm the origin returns HTTP 200. By default only the loopback interface on the Docker host receives the published port. To use another port, prefix the Compose command with `SITE_PORT=8788` and adjust the origin URL.
2. In [Cloudflare Tunnel](https://developers.cloudflare.com/tunnel/get-started/), select a healthy connector on this host or create one following Cloudflare’s installation steps. Store its credentials outside this repository.
3. Add a published application route for the public website hostname. Leave the path empty. Choose **HTTP** and set the service to **127.0.0.1:8787**. Cloudflare serves HTTPS to visitors. No inbound router port forward is needed.
4. Check the public HTTPS homepage, `/support/`, `/privacy/` and a nonexistent page (HTTP 404). Check a download points to the expected GitHub release. Leave script injection and third-party analytics disabled so the privacy page and content policy stay accurate.

For a 502, first test the origin from the connector's machine. If the connector runs in a container, use the next section. A stopped server or connector takes the site offline.

### When cloudflared runs in Docker

Use a dedicated external Docker network shared with your existing connector. Replace `website-tunnel` with that network's name. The override removes the host port and requires Docker Compose 2.24.4 or newer.

```sh
export TUNNEL_NETWORK=website-tunnel
docker compose -f website/compose.yaml -f website/compose.tunnel.yaml up -d --build --wait
```

Set the route's service to **http://agentmeter-site:8787**. Inside the connector, localhost refers to the connector itself. Keep the website off the private fleet network.

### Updates and rollback

Use a dedicated checkout. Save `git rev-parse HEAD` before updating, run `git pull --ff-only`, then repeat the same Compose command. For rollback, build the saved revision from a separate worktree with the same Compose project name. To stop the origin, use the same Compose files with `down`. Remove the public route if retiring the hostname.

## Run directly without Docker

Node.js 24 requires no package installation for the build, server or core tests.

```sh
node website/build.mjs
node --test website/test.mjs
node website/server.mjs
```

Open [the local preview](http://127.0.0.1:8787/). The server loads the public files once and listens on loopback by default. Restart it after rebuilding. Use a service supervisor if running this way permanently. Set `PORT` to change ports and keep `HOST` unset or set to `127.0.0.1` for a host connector.

## Move to Cloudflare Pages

Use [Pages Git integration](https://developers.cloudflare.com/pages/configuration/build-configuration/) with these settings.

| Setting | Value |
| --- | --- |
| Production branch | `main` |
| Framework preset | None |
| Root directory | Leave blank (repository root) |
| Build command | `node website/build.mjs` |
| Build output directory | `website/dist` |
| Environment variable | `NODE_VERSION=24` |

Alternatively upload **only the contents of website/dist**, including `_headers` and `404.html`. Each successful [website workflow](../.github/workflows/website.yml) also builds this directory as the `agentmeter-website` artifact. No server, tunnel or data migration is needed on Pages.

Test the Pages preview URL first. When ready, retire the old hostname route and its conflicting DNS record, then attach that hostname under the Pages project's custom domains. Verify HTTPS and downloads again before stopping the old origin. Keep any other tunnel routes intact.

## Maintain the site

- The [dashboard guide](support.html#workspace) and terminal picker use read-only examples from the matching documentation. Setup and timer tutorials identify the steps that create a connection or a rule. Product guides and the roadmap use the same stable tag as the installers. Preserve the older `#preview`, `#workspace` and `#engine-preview` bookmarks. Mobile links and enrollment are independent of desktop releases.
- The stable version in [release.mjs](release.mjs) pins documentation and downloads. The 0.9 site includes fifteen command examples, six product guides and a public verification report. The build reads dimensions from the Windows dashboard, Storage overview, build chain and managed report screenshots in `Desktop/screenshots`. Use only synthetic data. Keep the Docker allowlist and the website workflow’s path filters in sync with those files.
- Run both hosting modes and their tests after editing the site. Run the standalone tests before building with `SITE_BASE=/AgentMeter` because each build replaces `website/dist`. The browser check targets the standalone origin on loopback, normally port 8787. Set `SITE_TEST_PORT` to match a custom port.
- Update [release.mjs](release.mjs) only when a public stable release has all listed files. Run `node website/check-release.mjs` with GitHub CLI to verify the published URLs. Check platform requirements and signing language in the homepage and support guide. Draft builds stay off the download page.
- Edit [home.html](home.html), [layout.html](layout.html), [support.html](support.html) and [privacy.html](privacy.html). The build copies an explicit list of files. Add new assets to both the builder and Docker context allowlist. Keep real fleet information out of screenshots.
- The workflow checks routes, downloads, caching, headers and the running image. It exercises keyboard and pointer controls in Chrome across seven widths and saves screenshots. Test that missing observations actually remove the usual schedule, that switching hosts changes all sample metrics and that the 404 page stays outside the sitemap. Browser testing is optional locally and uses Chrome with `playwright-core` as shown in the workflow.
- Inter font files are bundled under the [SIL Open Font License](static/fonts/Inter-LICENSE.txt). See the [provider artwork license](../Logos/LICENSE) and [project license](../LICENSE).
