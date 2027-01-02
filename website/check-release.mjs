// Optional maintainer check. Building or serving the site never needs GitHub access.
import {execFileSync} from 'node:child_process'
import {createHash} from 'node:crypto'
import {readFileSync} from 'node:fs'
import {repo,version,files,companions,companionChecksums,download,androidTag,mobile} from './release.mjs'
import assert from 'node:assert/strict'

const release=JSON.parse(execFileSync('gh',[
  'release','view','v'+version,'--repo',repo,'--json','isDraft,isPrerelease,assets'
],{encoding:'utf8'}))
assert.equal(release.isDraft,false)
assert.equal(release.isPrerelease,false)
const mcp=JSON.parse(readFileSync(new URL('../server.json',import.meta.url),'utf8'))
const bundle=mcp.packages[0]
const mcpRelease=mcp.version===version ? release : JSON.parse(execFileSync('gh',[
  'release','view','v'+mcp.version,'--repo',repo,'--json','isDraft,isPrerelease,assets'
],{encoding:'utf8'}))
assert.equal(mcpRelease.isDraft,false)
assert.equal(mcpRelease.isPrerelease,false)
assert.equal(mcpRelease.assets.find(a=>a.url===bundle.identifier)?.digest,'sha256:'+bundle.fileSha256)
console.log('Matched public MCP bundle digest')
for (const key of [...Object.keys(files),'SHA256SUMS',...Object.keys(companions),companionChecksums]) {
  const expected=download(key)
  const asset=release.assets.find(asset=>asset.url===expected)
  assert.ok(asset && asset.size>0,'Missing or empty public asset '+expected)
  console.log('Verified '+asset.name)
}
const checksums=execFileSync('gh',[
  'release','download','v'+version,'--repo',repo,'--pattern',companionChecksums,'--output','-'
],{maxBuffer:65536})
const checksumAsset=release.assets.find(asset=>asset.url===download(companionChecksums))
assert.equal('sha256:'+createHash('sha256').update(checksums).digest('hex'),checksumAsset.digest,'companion manifest digest')
const hashes=new Map()
for (const line of checksums.toString('utf8').trimEnd().split(/\r?\n/)) {
  const entry=/^([a-f0-9]{64}) [ *]([A-Za-z0-9_.-]+)$/.exec(line)
  assert.ok(entry,'Malformed companion checksum entry')
  assert.ok(!hashes.has(entry[2]),'Duplicate checksum for '+entry[2])
  hashes.set(entry[2],entry[1])
}
for (const [key,name] of Object.entries(companions)) {
  const asset=release.assets.find(asset=>asset.url===download(key))
  assert.equal(asset.name,name)
  assert.ok(hashes.has(name),'Missing checksum for '+name)
  assert.equal(asset.digest,'sha256:'+hashes.get(name),name+' digest')
}
console.log('Matched public companion downloads to '+companionChecksums)
for (const [id,key] of [['agentmeter','win'],['kit3713-agentmeter','winCLI']]) {
  const file=new URL('../bucket/'+id+'.json',import.meta.url)
  const manifest=JSON.parse(readFileSync(file,'utf8'))
  const {url,hash}=manifest.architecture['64bit']
  assert.equal(manifest.version,version,id+' version')
  assert.equal(url,download(key),id+' package')
  assert.match(hash,/^[a-f0-9]{64}$/)
  const asset=release.assets.find(asset=>asset.url===url)
  assert.equal(asset.digest,'sha256:'+hash,id+' digest')
  if (key==='win') {
    assert.equal(manifest.innosetup,true)
    assert.equal(manifest.bin,'agentmeter.exe')
    assert.deepEqual(manifest.shortcuts,[['AgentMeterDesktop.exe','AgentMeter']])
  } else {
    assert.equal(manifest.extract_dir,'AgentMeter-CLI')
    assert.deepEqual(manifest.bin,[['agentmeter.exe','kit3713-agentmeter']])
  }
  console.log('Matched Scoop manifest '+id+' to '+asset.name)
}
const android=JSON.parse(execFileSync('gh',[
  'release','view',androidTag,'--repo',repo,'--json','isDraft,assets'
],{encoding:'utf8'}))
assert.equal(android.isDraft,false)
for(const url of [mobile.apk,mobile.apkChecksums]){
  assert.ok(android.assets.some(asset=>asset.url===url && asset.size>0),'Missing public Android asset '+url)
}
