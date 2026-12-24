// Optional maintainer check. Building or serving the site never needs GitHub access.
import {execFileSync} from 'node:child_process'
import {repo,version,files,download} from './release.mjs'
import assert from 'node:assert/strict'

const release=JSON.parse(execFileSync('gh',[
  'release','view','v'+version,'--repo',repo,'--json','isDraft,isPrerelease,assets'
],{encoding:'utf8'}))
assert.equal(release.isDraft,false)
assert.equal(release.isPrerelease,false)
for (const key of [...Object.keys(files),'SHA256SUMS']) {
  const expected=download(key)
  const asset=release.assets.find(asset=>asset.url===expected)
  assert.ok(asset && asset.size>0,'Missing or empty public asset '+expected)
  console.log('Verified '+asset.name)
}
