// Validate both download sets before publishing the staged site.
export const version = '0.9.7'
export const repo = 'https://github.com/Kit3713/AgentMeter'
export const release = repo + '/releases/tag/v' + version
export const docs = repo + '/blob/v' + version
export const files = {
  mac: 'macOS-arm64.pkg', zip: 'macOS-arm64.zip',
  win: 'Windows-x64-Setup.exe', linux: 'Linux-x86_64.AppImage',
  winCLI: 'Windows-x64-CLI.zip', linuxCLI: 'Linux-x86_64-CLI.tar.gz',
  plugins: 'Agent-Plugins.zip'
}
// Companion packages retain the filenames expected by their hosts. Even the
// unversioned filenames are pinned to this release, never to "latest".
export const companions = {
  linuxPanels: 'AgentMeter-'+version+'-Linux-Panels.zip',
  terminalKit: 'agentmeter-terminal.zip',
  vsix: 'agentmeter-status-'+version+'.vsix',
  rainmeter: 'AgentMeter-Rainmeter-'+version+'-x64.zip',
  streamDeck: 'io.github.kit3713.agentmeter.streamDeckPlugin'
}
export const companionChecksums = 'Companion-SHA256SUMS'
export const download = key => {
  const base = repo + '/releases/download/v' + version + '/'
  if (key === 'SHA256SUMS' || key === companionChecksums) return base + key
  if (Object.hasOwn(companions, key)) return base + companions[key]
  if (Object.hasOwn(files, key)) return base + 'AgentMeter-' + version + '-' + files[key]
  throw Error('Unknown asset ' + key)
}

// Mobile testing runs independently of desktop releases. Use verified public
// enrollment links only. An empty value keeps the corresponding store CTA off.
export const testFlight = 'https://testflight.apple.com/join/r7gJ2RHW'
export const testFlightApproved = false
export const playTest = '' // Open testing only
export const closedTest = '' // Play opt-in URL once the closed track accepts members
export const testerGroup = 'https://groups.google.com/g/agentmeter-android-testers/about'
export const androidTag = 'android-1.0-beta.4'
export const apkName = 'AgentMeter-Android-1.0-beta.4.apk'
export const androidURL = repo + '/releases/download/' + androidTag + '/'
export const mobile = {
  apk: androidURL + apkName,
  apkChecksums: androidURL + 'SHA256SUMS',
  androidNotes: repo + '/releases/tag/' + androidTag,
  phoneSource: repo + '/tree/' + androidTag + '/Phone'
}

export function betaLinks(ios,play,approved=false,closed=closedTest) {
  if (ios && !/^https:\/\/testflight\.apple\.com\/join\/[A-Za-z0-9]+$/.test(ios)) throw Error('Expected a public TestFlight invitation')
  const optIn = 'https://play.google.com/apps/testing/io.github.kit3713.agentmeter.mobile'
  if ((play && play !== optIn) || (closed && closed !== optIn)) throw Error('Expected the AgentMeter Play testing URL')
  return {
    testerGroup,
    groupButton: closed ? 'button' : 'button primary',
    playEnrollment: closed
      ? '<a class="button primary" href="'+closed+'">2. Opt in on Google Play</a>'
      : '<p class="review">Check back for the Play opt-in link</p>',
    playStep: closed ? 'Use the same account to opt in on Google Play and install AgentMeter.' : 'When the opt-in link appears here, open it with the same account to enroll on Google Play.',
    iosStatus: ios && approved ? 'Open to testers on TestFlight' : ios ? 'Check availability in TestFlight' : 'Invitation pending',
    iosAction: ios ? '<a class="button'+(approved?' primary':'')+'" href="'+ios+'">'+(approved?'Join TestFlight':'View TestFlight invite')+'</a>' : '<p class="pending">TestFlight invitation unavailable</p>',
    playStatus: play ? 'Choose Google Play or the standalone APK' : 'Standalone APK · Separate from Google Play',
    playAction: play ? '<a class="button primary" href="'+play+'">Join Google Play beta</a>' : '<a class="button primary" href="'+mobile.apk+'">Download beta APK</a>',
    androidExtra: play ? '<a href="'+mobile.apk+'">Download APK</a>' : '<a href="'+mobile.androidNotes+'">Release notes</a>'
  }
}
