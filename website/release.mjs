// Only change this after the public release has the complete set of downloads.
export const version = '0.6.1'
export const repo = 'https://github.com/Kit3713/AgentMeter'
export const release = repo + '/releases/tag/v' + version
export const files = {
  mac: 'macOS-arm64.pkg', zip: 'macOS-arm64.zip',
  win: 'Windows-x64-Setup.exe', linux: 'Linux-x86_64.AppImage',
  winCLI: 'Windows-x64-CLI.zip', linuxCLI: 'Linux-x86_64-CLI.tar.gz'
}
export const download = key => {
  if (key !== 'SHA256SUMS' && !Object.hasOwn(files, key)) throw Error('Unknown asset ' + key)
  return repo + '/releases/download/v' + version + '/' +
    (key === 'SHA256SUMS' ? key : 'AgentMeter-' + version + '-' + files[key])
}

// Mobile testing runs independently of desktop releases. Use verified public
// enrollment links only. An empty value keeps the corresponding store CTA off.
export const testFlight = ''
export const playTest = ''
export const androidTag = 'android-1.0-beta.4'
export const apkName = 'AgentMeter-Android-1.0-beta.4.apk'
export const androidURL = repo + '/releases/download/' + androidTag + '/'
export const mobile = {
  apk: androidURL + apkName,
  apkChecksums: androidURL + 'SHA256SUMS',
  androidNotes: repo + '/releases/tag/' + androidTag,
  phoneSource: repo + '/tree/' + androidTag + '/Phone'
}

export function betaLinks(ios,play) {
  if (ios && !/^https:\/\/testflight\.apple\.com\/join\/[A-Za-z0-9]+$/.test(ios)) throw Error('Expected a public TestFlight invitation')
  if (play && !/^https:\/\/play\.google\.com\/apps\/testing\/io\.github\.kit3713\.agentmeter\.mobile$/.test(play)) throw Error('Expected the AgentMeter open testing URL')
  return {
    iosAction: ios ? '<a class="button primary" href="'+ios+'">Join TestFlight</a>' : '<p class="pending">TestFlight · Awaiting Apple review</p>',
    playAction: play ? '<a href="'+play+'">Join Google Play beta</a>' : '<a href="'+mobile.androidNotes+'">Release notes</a>'
  }
}
