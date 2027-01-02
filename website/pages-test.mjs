import assert from 'node:assert/strict'
import {test} from 'node:test'
import {pages} from './search.mjs'
import {docs,release,files,download} from './release.mjs'
import {readFileSync,existsSync} from 'node:fs'

const root = new URL('./dist/',import.meta.url)
const here = '/AgentMeter/'
test('Pages HTML, CSS and 404 resolve every local resource under the project',()=>{
  for(const file of [...pages.map(p=>p.missing?'404.html':p.route.slice(1)+'index.html'),'style.css','widgets.css']){
    const data=readFileSync(new URL(file,root),'utf8')
    const links=[...data.matchAll(/(?:href="|src="|url\()([^")]+)/g)]
    assert.ok(links.length>0)
    for(const [,link] of links){
      if(link.startsWith('https://') || link.startsWith('#')) continue
      assert.ok(link.startsWith(here),file+' '+link)
      let name=new URL(link,'https://kit3713.github.io').pathname.slice(here.length)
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
  ids.push('storage')
  for(const file of ['storage','storage-chain','storage-fleet']){
    assert.ok(home.includes('src="'+here+file+'.png"'))
    assert.ok(home.includes('href="'+here+file+'.png"'))
  }
  assert.ok(support.includes('href="'+docs+'/docs/storage.md"'))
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

test('project site uses public canonical routes without claiming the host robots file',()=>{
  const prefix='https://kit3713.github.io'+here
  const map=readFileSync(new URL('sitemap.xml',root),'utf8')
  for(const page of pages.filter(p=>!p.missing)){
    const url=prefix+page.route.slice(1)
    assert.ok(map.includes('<loc>'+url+'</loc>'))
    const html=readFileSync(new URL(page.route.slice(1)+'index.html',root),'utf8')
    assert.ok(html.includes('rel="canonical" href="'+url+'"'))
    const share=['home','widgets'].includes(page.file)?'widgets/share.png':'share.png'
    assert.ok(html.includes('property="og:image" content="'+prefix+share+'"'))
    assert.doesNotMatch(html,/\/AgentMeter\/AgentMeter\/|href="\/guides\/|src="\/examples\//)
  }
  assert.doesNotMatch(map,/404\.html|index\.html|localhost|127\.0\.0\.1/)
  assert.equal(existsSync(new URL('robots.txt',root)),false)
})
