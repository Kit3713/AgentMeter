// Only change this after the public release has the complete set of downloads.
export const version = '0.5.0'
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
