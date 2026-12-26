import assert from 'node:assert/strict'
import {test} from 'node:test'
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
