import {test, before, after} from 'node:test'
import {once} from 'node:events'
import {readFileSync} from 'node:fs'
import assert from 'node:assert/strict'
import {origin} from './server.mjs'
import {headers} from './headers.mjs'
import {download, files, release, repo, version} from './release.mjs'

let server, url
const get = (path, options) => fetch(url+path, options)
before(async()=>{
  server=origin().listen(0,'127.0.0.1')
  await once(server,'listening')
  url='http://127.0.0.1:'+server.address().port
})
after(()=>server.close())

test('Pages and local hosting use the same content and headers',async()=>{
  const rules=readFileSync(new URL('dist/_headers',import.meta.url),'utf8')
  for (const page of ['/','/privacy/','/support/','/404.html']) {
    const response=await get(page)
    assert.equal(response.status,200)
    const body=await response.text()
    assert.doesNotMatch(body,/{{/)
    assert.equal(body,readFileSync(new URL('dist'+page+(page.endsWith('/')?'index.html':''),import.meta.url),'utf8'))
    for (const [key,value] of Object.entries(headers)) {
      assert.equal(response.headers.get(key),value)
      assert.ok(rules.includes('  '+key+': '+value+'\n'))
    }
  }
})
test('page links, fragments, icon symbols, fonts and images resolve', async()=>{
  const refs = new Set()
  for (const page of ['/','/privacy/','/support/','/404.html','/style.css']) {
    const body=await (await get(page)).text()
    for (const [,link] of body.matchAll(/(?:href="|src="|url\()([^")]+)/g)) {
      if (!link.startsWith('https://')) refs.add(new URL(link,url+page).href)
    }
  }
  for (const ref of refs) {
    const {pathname,hash,origin}=new URL(ref)
    assert.equal(origin,url)
    const response=await get(pathname)
    assert.equal(response.status,200,ref)
    if(hash) assert.ok((await response.text()).includes('id="'+hash.slice(1)+'"'),ref)
    else assert.ok((await response.arrayBuffer()).byteLength>0,ref)
  }
})
test('downloads point to one explicit stable release',async()=>{
  const page=await (await get('/')).text()
  for(const link of [release,...Object.keys(files).map(download),download('SHA256SUMS')])
    assert.ok(page.includes('href="'+link+'"'),link)
  const stable=page.match(/<section [^>]*id="download"[^>]*>([\s\S]*?)<\/section>/)?.[1]
  assert.ok(stable?.includes('Stable release · v'+version))
  assert.doesNotMatch(stable,/swift-parity|preview/i)
  const links=[...stable.matchAll(/href="([^"]*\/releases\/download\/[^"]+)"/g)].map(match=>match[1])
  assert.deepEqual(links.sort(),[...Object.keys(files).map(download),download('SHA256SUMS')].sort())
  assert.throws(()=>download('typo'))
})
test('the desktop preview leads to a read-only guide and branch documentation', async()=>{
  const home=await (await get('/')).text()
  const support=await (await get('/support/')).text()
  const teaser=home.match(/<aside id="preview"[^>]*>([\s\S]*?)<\/aside>/)?.[1]
  const guide=support.match(/<section id="engine-preview"[^>]*>([\s\S]*?)<\/section>/)?.[1]
  assert.ok(teaser?.includes('Development preview'))
  assert.ok(teaser.includes('href="/support/#engine-preview"'))
  assert.ok(guide?.includes('Workspace → Analytics'))
  assert.ok(guide.includes('href="/#download"'))
  for (const section of [teaser,guide]) {
    assert.ok(section.includes('stable v'+version))
    assert.doesNotMatch(section,/\/releases\/download\/|--apply|--labels/)
  }
  const branch=repo+'/blob/feature/swift-parity/'
  for (const file of ['ROADMAP.md','docs/engine.md','docs/analytics.md','docs/laboratory.md']) {
    const section=file==='ROADMAP.md' ? teaser : guide
    assert.ok(section.includes('href="'+branch+file+'"'),file)
    assert.ok(readFileSync(new URL('../'+file,import.meta.url),'utf8').length>0)
  }
  const query=guide.match(/<code>([^<]+)<\/code>/)?.[1]
  assert.equal(query,'agentmeter analytics --since 7d --by provider --compare --heatmap --json')
  assert.ok(readFileSync(new URL('../docs/analytics.md',import.meta.url),'utf8').includes(query))
})
test('static origin handles missing content, redirects, methods and revalidation',async()=>{
  for(const path of ['/missing','/_headers','/server.mjs','/README.md']) {
    const response=await get(path)
    assert.equal(response.status,404)
    assert.match(await response.text(),/Page not found/)
  }
  assert.equal((await get('/support',{redirect:'manual'})).headers.get('location'),'/support/')
  assert.equal((await get('/',{method:'POST'})).status,405)
  const head=await get('/site.js?cache=1',{method:'HEAD'})
  assert.equal(await head.text(),'')
  assert.match(head.headers.get('content-type'),/^text\/javascript/)
  assert.equal((await get('/site.js',{headers:{'If-None-Match':head.headers.get('etag')}})).status,304)
})

test('mobile links separate signed downloads from public beta invitations', async()=>{
  const {mobile,betaLinks,testFlight,playTest,closedTest,testerGroup}=await import('./release.mjs')
  const page=await (await get('/')).text()
  for(const link of [mobile.apk,mobile.apkChecksums,mobile.phoneSource,...[testFlight,playTest].filter(Boolean)])
    assert.ok(page.includes('href="'+link+'"'),link)
  assert.doesNotMatch(page,/appstoreconnect\.apple\.com|play\.google\.com\/console|\.aab"|\.ipa"/)
  assert.match(betaLinks('','').iosAction,/Awaiting Apple review/)
  const invitation='https://testflight.apple.com/join/ABcd1234'
  const pending=betaLinks(invitation,'',false,'')
  const optIn='https://play.google.com/apps/testing/io.github.kit3713.agentmeter.mobile'
  assert.match(pending.playEnrollment,/awaits Google approval/)
  assert.doesNotMatch(pending.playEnrollment,/href=/)
  const enrolled=betaLinks(invitation,'',false,optIn)
  assert.ok(enrolled.playEnrollment.includes('href="'+optIn+'"'))
  assert.match(enrolled.playEnrollment,/Opt in on Google Play/)
  assert.doesNotMatch(enrolled.playEnrollment,/awaits Google approval/)
  assert.throws(()=>betaLinks(invitation,'',false,'https://play.google.com/apps/testing/another.app'))
  assert.equal(page.includes('href="'+optIn+'"'),Boolean(playTest || closedTest))
  assert.equal(page.includes('id="play-test"'),!playTest)
  if (!playTest) {
    assert.equal(testerGroup,'https://groups.google.com/g/agentmeter-android-testers/about')
    assert.ok(page.includes('href="'+testerGroup+'"'))
    assert.match(page,/12 Android testers/)
    assert.match(page,/14 consecutive days/)
    assert.match(page,/Join group/)
    assert.equal(page.includes('awaits Google approval'),!closedTest)
    assert.equal(page.includes('2. Opt in on Google Play'),Boolean(closedTest))
  }
  assert.match(pending.iosAction,/View TestFlight invite/)
  assert.match(pending.iosStatus,/after Apple review/)
  assert.ok(pending.playAction.includes(mobile.apk))
  const open=betaLinks(invitation,optIn,true)
  assert.match(open.iosAction,/Join TestFlight/)
  assert.match(open.playAction,/Join Google Play beta/)
  assert.ok(open.androidExtra.includes(mobile.apk))
  assert.match(page,/AgentMeter open beta/)
  assert.throws(()=>betaLinks('https://appstoreconnect.apple.com/apps',''))
  assert.throws(()=>betaLinks('','https://play.google.com/console'))
})
