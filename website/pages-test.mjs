import assert from 'node:assert/strict'
import {test} from 'node:test'
import {docs,release,files,download,version} from './release.mjs'
import {readFileSync,existsSync} from 'node:fs'

const root = new URL('./dist/',import.meta.url)
const here = '/AgentMeter/'
test('Pages HTML, CSS and 404 resolve every local resource under the project',()=>{
  for(const file of ['index.html','support/index.html','privacy/index.html','404.html','style.css']){
    const data=readFileSync(new URL(file,root),'utf8')
    const links=[...data.matchAll(/(?:href="|src="|url\()([^")]+)/g)]
    assert.ok(links.length>0)
    for(const [,link] of links){
      if(link.startsWith('https://') || link.startsWith('#')) continue
      assert.ok(link.startsWith(here),file+' '+link)
      let name=link.split('#')[0].slice(here.length)
      if(!name || name.endsWith('/')) name+='index.html'
      assert.ok(existsSync(new URL(name,root)),file+' '+name)
    }
  }
  assert.equal(existsSync(new URL('_headers',root)),false)
})
test('dashboard, Fleet access and downloads keep the correct project and release paths',()=>{
  const home=readFileSync(new URL('index.html',root),'utf8')
  const support=readFileSync(new URL('support/index.html',root),'utf8')
  const ids=['workspace','management','phone']
  if (!version.startsWith('0.7.')) {
    ids.push('storage')
    for(const file of ['storage','storage-chain','storage-fleet']){
      assert.ok(home.includes('src="'+here+file+'.png"'))
      assert.ok(home.includes('href="'+here+file+'.png"'))
    }
    assert.ok(support.includes('href="'+docs+'/docs/storage.md"'))
  }
  for(const id of ids){
    assert.ok(home.includes('href="'+here+'support/#'+id+'"'))
    assert.ok(support.includes('id="'+id+'"'))
  }
  assert.ok(home.includes('id="preview"') && support.includes('id="engine-preview"'))
  assert.ok(support.includes('href="'+here+'#cli"') && home.includes('id="cli"'))
  for(const url of [release,docs+'/ROADMAP.md',...Object.keys(files).map(download),download('SHA256SUMS')])
    assert.ok(home.includes('href="'+url+'"'),url)
  assert.ok(support.includes('href="'+here+'#download"'))
  assert.ok(home.includes('id="download"'))
})
