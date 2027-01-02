import {test, before, after} from 'node:test'
import {createHash} from 'node:crypto'
import {once} from 'node:events'
import {readFileSync} from 'node:fs'
import assert from 'node:assert/strict'
import {origin} from './server.mjs'
import {pages} from './search.mjs'
import {guides} from './guides.mjs'
import {headers} from './headers.mjs'
import {download, files, companions, companionChecksums, release, repo, docs, version} from './release.mjs'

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
  for (const page of pages.map(p=>p.route)) {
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
  for (const page of [...pages.map(p=>p.route),'/style.css','/widgets.css']) {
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
  assert.match(version,/^\d+\.\d+\.\d+$/)
  assert.equal(release,repo+'/releases/tag/v'+version)
  assert.deepEqual(files,{
    mac:'macOS-arm64.pkg',zip:'macOS-arm64.zip',win:'Windows-x64-Setup.exe',
    linux:'Linux-x86_64.AppImage',winCLI:'Windows-x64-CLI.zip',linuxCLI:'Linux-x86_64-CLI.tar.gz',
    plugins:'Agent-Plugins.zip'
  })
  for(const [key,suffix] of Object.entries(files))
    assert.equal(download(key),repo+'/releases/download/v'+version+'/AgentMeter-'+version+'-'+suffix)
  assert.equal(download('SHA256SUMS'),repo+'/releases/download/v'+version+'/SHA256SUMS')
  assert.match(stable,/Apple silicon · macOS 14\+<br>Signed app and installer/)
  assert.match(stable,/Windows 10 or 11 · x64<br>Unsigned installer/)
  assert.match(stable,/x86-64 · X11 or XWayland/)
  assert.throws(()=>download('typo'))
})
test('stable dashboard guides keep old bookmarks and link to versioned documentation',async()=>{
  const home=await (await get('/')).text()
  const support=await (await get('/support/')).text()
  assert.equal(docs,repo+'/blob/v'+version)
  assert.doesNotMatch(home+support,/feature\/swift-parity|Development preview|Shared engine preview|v0\.6\.1/)
  assert.ok(home.includes('id="preview"') && support.includes('id="engine-preview"'))
  assert.ok(home.includes('New in v'+version))
  assert.ok(home.includes('href="/support/#workspace"') && support.includes('id="workspace"'))
  assert.ok(home.includes('href="/support/#management"') && support.includes('id="management"'))
  assert.ok(support.includes('Usage → Analytics') && support.includes('Views → Show CLI query'))
  assert.ok(support.includes('private filter values'))
  assert.ok(support.includes('Fleet → Management') && support.includes('expiring permission'))
  assert.ok(support.includes('Install stable v'+version) && support.includes(download('SHA256SUMS')))
  for(const file of ['ROADMAP.md','METRICS.md','FLEET.md','Desktop/README.md','docs/history.md',
    'docs/analytics.md','docs/execution.md','docs/diagnostics.md','docs/laboratory.md','docs/finance.md',
    'docs/fleet-management.md','docs/storage.md','docs/storage-folders.md',
    'docs/storage-health.md','docs/storage-audit.md','docs/fleet-tools-ui.md','docs/fleet-tools.md',
    'docs/fleet-coverage.md','docs/quotas.md','docs/storage-linux.md']) {
    assert.ok((home+support).includes('href="'+docs+'/'+file),file)
    assert.ok(readFileSync(new URL('../'+file,import.meta.url),'utf8').length>0)
  }
})
test('the power guide distinguishes missing hosts from zero and links current release evidence',async()=>{
  const [guide,help,library,index]=await Promise.all(['/guides/power/','/support/','/guides/','/llms.txt'].map(async path=>(await get(path)).text()))
  const receipt=repo+'/blob/main/docs/verification-'+version+'.md'
  for (const content of [guide,library,index])assert.ok(content.includes(receipt))
  for (const content of [guide,help])assert.ok(content.includes('agentmeter power --fleet --json'))
  assert.ok(guide.includes('id="fleet-totals"') && help.includes('href="/guides/power/#fleet-totals"'))
  assert.ok(help.includes('id="power-gaps"') && guide.includes('href="/support/#power-gaps"'))
  for (const field of ['systemWHosts','aiWHosts','powerEnergy.seconds','powerEnergy.localSeconds'])assert.ok(guide.includes('<code>'+field+'</code>'))
  assert.ok(index.includes(docs+'/docs/power.md#when-watts-are-missing'))
})
test('the storage guide and permissions match the published desktop generation',async()=>{
  const [home,support,privacy]=await Promise.all(['/','/support/','/privacy/'].map(async path=>(await get(path)).text()))
  assert.doesNotMatch(home+support,/Workspace/)
  for(const term of ['Largest increase','agentmeter fleet watch --history','agentmeter claude --json',
                      'agentmeter quotas --account CC --latest --json','No 5h cap'])
    assert.ok(support.includes(term),term)
  for(const section of ['Activity','Usage','Performance','Storage','Local AI','Fleet','Diagnostics'])
    assert.ok(support.includes(section),section)
  assert.ok(home.includes('href="/#storage"') && home.includes('href="/support/#storage"'))
  assert.match(home, /src="\/storage.png" width="\d+" height="\d+"/)
  for(const id of ['overview','build','fleet']){
    assert.ok(home.includes('aria-controls="'+id+'-example"'))
    assert.ok(home.includes('<figure id="'+id+'-example">'))
  }
  for(const image of ['storage','storage-chain','storage-fleet']){
    const response=await get('/'+image+'.png')
    assert.equal(response.status,200)
    assert.match(response.headers.get('content-type'),/^image\/png/)
    await response.arrayBuffer()
  }
  assert.ok(home.includes('Windows process transfers can include network traffic'))
  assert.ok(home.includes('completed disk requests'))
  assert.ok(home.includes('Keep your place.') && home.includes('Switch computers and keep Storage open.'))
  assert.ok(support.includes('Explore writers') && support.includes('Continue scan'))
  assert.ok(support.includes('Set up viewing') && support.includes('lifetime estimate'))
  assert.ok(support.includes('Connections → Remote setup') && support.includes('Connections and details → More → Remote setup'))
  for (const guide of ['fleet-dashboard','fleet-transport-research']) {
    assert.ok(support.includes('href="'+docs+'/docs/'+guide+'.md"'))
    assert.ok(readFileSync(new URL('../docs/'+guide+'.md',import.meta.url),'utf8').length>500)
  }
  assert.ok(support.includes('Storage → Overview') && support.includes('Live I/O'))
  assert.ok(support.includes('Show runs') && support.includes('agentmeter storage writers --since 7d --by chain --labels --json'))
  assert.ok(support.includes('Measure AI data') && support.includes('Check now'))
  assert.ok(support.includes('Check disk writes') && support.includes('machine-wide sample'))
  assert.ok(support.includes('Windows process transfers can include network traffic'))
  assert.ok(support.includes('Usage → Analytics → Fleet usage') && support.includes('opaque IDs'))
  assert.ok(support.includes('manage inspect studio storage writers') && support.includes('Read cache'))
  assert.ok(privacy.includes('audit receipt') && privacy.includes('private paths'))
  assert.ok(privacy.includes('Storage measurements') && privacy.includes('opaque IDs'))
})
test('terminal examples are read-only commands from the matching guide',async()=>{
  const home=await (await get('/')).text()
  const support=await (await get('/support/')).text()
  const examples=[...home.matchAll(/data-command="([^"]+)" data-summary="([^"]+)">([^<]+)<\/button>/g)]
  const sections=['Analytics','Execution tree','Incidents','Model lab','Costs','Management']
  const guides=['analytics','execution','diagnostics','laboratory','finance','fleet-management']
  sections.push('Performance','Storage','Drive health','Power','Day history','Watchdogs')
  guides.push('diagnostics','storage','storage-health','power','day-history','watchdog-timers')
  sections.push('AI privacy','System checks','Update Center')
  guides.push('ai-privacy','developer-system','verified-updates')
  assert.ok(support.includes('<code>agentmeter storage --since 7d --json</code>'))
  assert.equal(examples[6][1],'agentmeter impact --since 1h --json')
  assert.equal(examples[7][1],'agentmeter storage --since 7d --json')
  assert.equal(examples[8][1],'agentmeter storage health --json')
  assert.equal(examples[9][1],'agentmeter power --since 24h --details --json')
  assert.equal(examples[10][1],'agentmeter days --days 84 --fleet --json')
  assert.equal(examples[11][1],'agentmeter timer list --fleet --json')
  assert.deepEqual(examples.map(match=>match[3]),sections)
  for(const [i,[,command,summary]] of examples.entries()) {
    assert.match(command,/^agentmeter (analytics|tree|incidents|lab|finance|manage list|impact|storage|power|days|timer list|doctor|update) [A-Za-z0-9 -]*--json$/)
    assert.doesNotMatch(command,/--apply|--labels|--scan|--refresh|--sync/)
    assert.ok(summary.length>20)
    const guide=readFileSync(new URL('../docs/'+guides[i]+'.md',import.meta.url),'utf8')
    assert.ok(guide.includes(command),command)
  }
  assert.ok(support.includes('<code>'+examples[0][1]+'</code>'))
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
  assert.match(betaLinks('','').iosAction,/TestFlight invitation unavailable/)
  assert.doesNotMatch(page,/awaits Google approval|after Apple review|iPadOS 26\+ · Build \d+/)
  const invitation='https://testflight.apple.com/join/ABcd1234'
  const pending=betaLinks(invitation,'',false,'')
  const optIn='https://play.google.com/apps/testing/io.github.kit3713.agentmeter.mobile'
  assert.match(pending.playEnrollment,/Check back for the Play opt-in link/)
  assert.doesNotMatch(pending.playEnrollment,/href=/)
  const enrolled=betaLinks(invitation,'',false,optIn)
  assert.ok(enrolled.playEnrollment.includes('href="'+optIn+'"'))
  assert.match(enrolled.playEnrollment,/Opt in on Google Play/)
  assert.doesNotMatch(enrolled.playEnrollment,/Check back for/)
  assert.throws(()=>betaLinks(invitation,'',false,'https://play.google.com/apps/testing/another.app'))
  assert.equal(page.includes('href="'+optIn+'"'),Boolean(playTest || closedTest))
  assert.equal(page.includes('id="play-test"'),!playTest)
  if (!playTest) {
    assert.equal(testerGroup,'https://groups.google.com/g/agentmeter-android-testers/about')
    assert.ok(page.includes('href="'+testerGroup+'"'))
    assert.match(page,/12 Android testers/)
    assert.match(page,/14 consecutive days/)
    assert.match(page,/Join group/)
    assert.equal(page.includes('Check back for the Play opt-in link'),!closedTest)
    assert.equal(page.includes('2. Opt in on Google Play'),Boolean(closedTest))
  }
  assert.match(pending.iosAction,/View TestFlight invite/)
  assert.match(pending.iosStatus,/Check availability in TestFlight/)
  assert.ok(pending.playAction.includes(mobile.apk))
  const open=betaLinks(invitation,optIn,true)
  assert.match(open.iosAction,/Join TestFlight/)
  assert.match(open.playAction,/Join Google Play beta/)
  assert.ok(open.androidExtra.includes(mobile.apk))
  assert.match(page,/AgentMeter open beta/)
  assert.throws(()=>betaLinks('https://appstoreconnect.apple.com/apps',''))
  assert.throws(()=>betaLinks('','https://play.google.com/console'))
})

test('people and crawlers get the same pages, text, share images and public paths',async()=>{
  const publicRoot=process.env.SITE_URL || 'https://kit3713.github.io/AgentMeter/'
  const xml=await get('/sitemap.xml')
  assert.equal(xml.status,200)
  assert.match(xml.headers.get('content-type'),/^application\/xml/)
  const urls=[...(await xml.text()).matchAll(/<loc>([^<]+)<\/loc>/g)].map(m=>m[1])
  const canonical=new Set(), titles=new Set(), descriptions=new Set()
  for (const page of pages) {
    const html=await (await get(page.route)).text()
    assert.equal((html.match(/<h1[ >]/g)||[]).length,1,page.route)
    assert.equal((html.match(/<main[ >]/g)||[]).length,1,page.route)
    assert.doesNotMatch(html,/<(?:img|iframe|script)[^>]+src="https?:|<link[^>]+(?:stylesheet|preconnect)[^>]*href="https?:/)
    assert.equal(new Set([...html.matchAll(/\bid="([^"]+)"/g)].map(m=>m[1])).size,(html.match(/\bid="/g)||[]).length,'duplicate DOM id '+page.route)
    if(page.missing){
      assert.match(html,/content="noindex"/)
      assert.doesNotMatch(html,/rel="canonical"|application\/ld\+json/)
      continue
    }
    const full=publicRoot+page.route.slice(1)
    assert.equal((html.match(/rel="canonical"/g)||[]).length,1)
    assert.ok(html.includes('rel="canonical" href="'+full+'"'))
    assert.ok(html.includes('property="og:url" content="'+full+'"'))
    const share=['home','widgets'].includes(page.file)?'widgets/share.png':'share.png'
    assert.ok(html.includes('property="og:image" content="'+publicRoot+share+'"'))
    assert.ok(html.includes('name="twitter:image" content="'+publicRoot+share+'"'))
    assert.ok(html.includes('name="twitter:card" content="summary_large_image"'))
    assert.doesNotMatch(html,/noindex|nofollow|feature\/swift-parity|release\/download\/v0\.8/i)
    const graph=JSON.parse(html.match(/<script type="application\/ld\+json">([^<]+)<\/script>/)[1])['@graph']
    const item=graph.find(obj=>obj.url===full && obj['@id']===full+'#page')
    assert.equal(item.name,html.match(/<title>([^<]+)<\/title>/)[1])
    assert.equal(item.description,html.match(/<meta name="description" content="([^"]+)"/)[1])
    assert.ok(item.description.length>=55 && item.description.length<=180)
    assert.ok(html.includes('property="og:description" content="'+item.description+'"'))
    if(page.file==='home'){
      assert.equal(item.mainEntity.version,version)
      assert.equal(item.mainEntity.codeRepository,repo)
      assert.equal(item.mainEntity.subjectOf.url,release)
      assert.equal(item.mainEntity.isAccessibleForFree,true)
    } else {
      const chain=graph.find(obj=>obj['@type']==='BreadcrumbList').itemListElement
      assert.ok(chain.length>=2)
      assert.equal(chain[0].item,publicRoot)
      assert.equal(chain.at(-1).item,full)
      assert.equal(chain.at(-1).position,chain.length)
      assert.match(html,/aria-label="Breadcrumb"/)
    }
    if(page.guide) {
      assert.equal(item['@type'],'TechArticle')
      assert.match(html,/<article class="wrap prose guide">/)
      assert.match(html,/<code>agentmeter /)
      assert.ok(html.includes('href="/#download"'))
      assert.match(html,/id="[^"]+">[^<]+\?*<\/h2>/)
      assert.ok(item.image.startsWith(publicRoot))
      const src='/'+item.image.slice(publicRoot.length)
      assert.ok(html.includes('src="'+src+'"'))
      assert.equal((await get(src)).status,200)
    }
    canonical.add(full)
    titles.add(item.name)
    descriptions.add(item.description)
  }
  assert.equal(guides.length,6)
  assert.deepEqual(new Set(urls),canonical)
  for(const n of [urls.length,canonical.size,descriptions.size,titles.size])assert.equal(n,13)
  const robots=await (await get('/robots.txt')).text()
  assert.equal(robots,'User-agent: *\nAllow: /\nSitemap: '+publicRoot+'sitemap.xml\n')
  const image=Buffer.from(await (await get('/share.png')).arrayBuffer())
  assert.deepEqual([image.readUInt32BE(16),image.readUInt32BE(20)],[1200,630])
})

test('the research, examples, CLI and plugins are connected to download and setup pages',async()=>{
  const text=async path=>(await get(path)).text()
  const home=await text('/')
  const library=await text('/guides/')
  const help=await text('/support/')
  assert.ok(home.includes('href="/guides/"'))
  assert.ok(home.includes('href="'+docs+'/docs/usage-research-0.9.md"'))
  assert.ok(library.includes('href="'+docs+'/docs/usage-research-0.9.md"'))
  assert.ok(home.includes('href="'+repo+'/blob/main/docs/agent-plugins.md"'))
  assert.ok(home.includes('href="https://github.com/Kit3713/homebrew-tap"'))
  assert.ok(home.includes('href="'+repo+'/tree/main/bucket"'))
  assert.ok(home.includes('href="'+docs+'/ACCESSIBILITY.md"'))
  for(const guide of guides) {
    const route='/guides/'+guide.slug+'/'
    for(const content of [home,library,help])assert.ok(content.includes('href="'+route+'"'),route)
    const article=await text(route)
    assert.ok(article.includes('href="'+docs+'/docs/'))
    assert.ok(article.includes('href="/guides/"'))
    assert.match(article,/loading="lazy"/)
  }
  for(const page of pages){
    const body=await text(page.route)
    for (const [,href] of body.matchAll(/href="(https:\/\/github\.com\/Kit3713\/AgentMeter\/blob\/[^"]+)"/g)) {
      const file=href.split('#')[0].split('/blob/')[1].split('/').slice(1).join('/')
      assert.ok(href.startsWith(docs+'/') || href.startsWith(repo+'/blob/main/'),href)
      assert.ok(file && !file.includes('..'))
      assert.ok(readFileSync(new URL('../'+file,import.meta.url)).length>0,href)
    }
  }
})

test('the agent index links to guides, the plugin and the local MCP bundle',async()=>{
  const root=process.env.SITE_URL || 'https://kit3713.github.io/AgentMeter/'
  const index=await (await get('/llms.txt')).text()
  const data=await get('/ai-catalog.json')
  assert.equal(data.status,200)
  assert.match(data.headers.get('content-type'),/^application\/ai-catalog\+json/)
  const catalog=await data.json()
  assert.match(index,/^# AgentMeter\n/)
  assert.ok(index.includes(release))
  for(const page of pages.filter(p=>!p.missing)){
    const html=await (await get(page.route)).text()
    assert.ok(html.includes('href="/llms.txt"'))
    assert.ok(html.includes('rel="ai-catalog" href="/ai-catalog.json"'))
    if(page.guide)assert.ok(index.includes(root+page.route.slice(1)))
  }
  assert.equal(catalog.specVersion,'1.0')
  assert.equal(catalog.entries.length,2)
  const mcp=catalog.entries[1]
  assert.equal(mcp.type,'application/mcp-server+json')
  assert.deepEqual(mcp.data,await (await get('/server.json')).json())
  assert.equal(mcp.data.name,'io.github.Kit3713/agentmeter')
  assert.equal(mcp.data.repository.url,repo)
  assert.equal(mcp.version,mcp.data.version)
  assert.equal(mcp.data.remotes,undefined)
  assert.equal(mcp.data.packages.length,1)
  const bundle=mcp.data.packages[0]
  assert.equal(bundle.registryType,'mcpb')
  assert.deepEqual(bundle.transport,{type:'stdio'})
  assert.equal(bundle.identifier,repo+'/releases/download/v'+mcp.version+'/AgentMeter-'+mcp.version+'.mcpb')
  assert.match(bundle.fileSha256,/^[a-f0-9]{64}$/)
  const entry=catalog.entries[0]
  assert.equal(entry.type,'application/agent-plugins+zip')
  assert.equal(entry.version,version)
  assert.equal(entry.url,download('plugins'))
  assert.equal(entry.data,undefined)
  assert.doesNotMatch(JSON.stringify(catalog)+index,/localhost|127\.0\.0\.1|\/Users\/|ssh:\/\/|\/home\//)
})

test('the AI privacy guide distinguishes saved access, observations and private Fleet permissions',async()=>{
  const text=async path=>(await get(path)).text()
  const [guide,home,privacy,help,index]=await Promise.all(
    ['/guides/ai-privacy/','/','/privacy/','/support/','/llms.txt'].map(text))
  for (const link of ['/guides/ai-privacy/','/support/#updates']) assert.ok(home.includes('href="'+link+'"'))
  assert.ok(home.includes('name="evidence"') && home.includes('2 requests marked remote'))
  for(const page of [guide,privacy,help]) assert.ok(page.includes('/guides/ai-privacy/')||page.includes('Did my AI agent'))
  assert.ok(guide.includes('agentmeter doctor --privacy --json') && guide.includes('id="local-ai"'))
  assert.ok(guide.includes('11 of 16') && guide.includes('cannot establish an upload'))
  for (const page of [guide,index]) assert.ok(page.includes(docs+'/docs/ai-privacy-research.md'))
  for (const page of [help,privacy]) assert.ok(page.includes('<code>ai-privacy</code>'))
  assert.ok(privacy.includes('id="ai-review"') && privacy.includes('15 minutes'))
  for(const command of ['update --all','update --history','update --tool codex --refresh'])
    assert.ok(help.includes('<code>agentmeter '+command+'</code>'))
})

test('the WinGet privacy link provides the full product policy and distinct anchors',async()=>{
  const security=await (await get('/security/')).text()
  const policy=await (await get('/privacy/')).text()
  const embedded=security.split('<details class="product-policy">')[1]?.split('</details>')[0]
  assert.ok(embedded && security.includes('id="privacy-policy"'))
  assert.ok(security.includes('href="/privacy/">Privacy policy'))
  const ids=[...security.matchAll(/\bid="([^"]+)"/g)].map(m=>m[1])
  assert.equal(new Set(ids).size,ids.length)
  for (const key of ['local','ai-review','private-alerts','fleet','checks','controls']) {
    assert.ok(policy.includes('id="'+key+'"') && embedded.includes('id="policy-'+key+'"'))
  }
  for(const match of embedded.matchAll(/href="#([^"]+)"/g))assert.ok(ids.includes(match[1]))
  const original=policy.split('<section class="wrap prose">')[1].split('</section>')[0]
  const passages=[...original.matchAll(/<(p|li)>(.*?)<\/\1>/g)]
  assert.ok(passages.length>20)
  for(const [,tag,body] of passages)assert.ok(embedded.includes('<'+tag+'>'+body+'</'+tag+'>'))
})

test('security distinguishes snapshots from offline rules and links to each platform test',async()=>{
  const [security,home,help,privacy,index]=await Promise.all(
    ['/security/','/','/support/','/privacy/','/llms.txt'].map(async path=>(await get(path)).text()))
  assert.ok(home.includes('href="/security/"') && privacy.includes('href="/security/#replay"'))
  assert.ok(help.includes('href="/security/#coverage"') && index.includes('/security/'))
  assert.ok(security.includes('Simulated Linux server'))
  assert.ok(security.includes('Security &amp; Privacy · v'+version) && security.includes(repo+'/issues/33'))
  assert.ok(security.includes(repo+'/blob/main/docs/security-coverage.md'))
  assert.ok(security.includes('src="/security-preview.png"'))
  assert.ok(security.includes('id="private-alerts"') && security.includes('Simulated report'))
  assert.ok(security.includes(repo+'/wiki/Private-alerts'))
  assert.ok(security.includes('Live audit delivery still needs verification'))
  assert.ok(security.includes(repo+'/wiki/Private-alerts-evidence'))
  assert.ok(privacy.includes('id="private-alerts"') && privacy.includes('within 90 seconds'))
  assert.ok(security.includes('href="/support/#mac-verification"'))
  assert.ok(help.includes('id="mac-verification"') && help.includes('Use session recipient'))
  assert.ok(help.includes('private alerts') && home.includes('/security/#private-alerts'))
  assert.doesNotMatch(security+help+home+privacy,/0[.]9[.]5 in development|0[.]9[.]5 development preview|Diagnostics → Overview → Privacy/)
  assert.ok(security.includes('installation IDs and public key fingerprint'))
  assert.ok(security.includes(repo+'/actions/runs/53089890822/job/164398755781'))
  assert.ok(security.includes('six matching test events and excluded 18 others'))
  assert.equal((await get('/security-preview.png')).status,200)
  for(const title of ['Process tree','TCP connections','Saved configuration','OS events','Agent hooks','Destination flows'])
    assert.ok(security.includes('<dt>'+title+'</dt>'))
  for(const text of ['AgentMeter does not block activity','Synthetic replay','Insufficient evidence','id="replay-gap"',
      'agentmeter doctor --machine studio --privacy --inspect --json','ai-privacy','insights','15 minutes',
      'remain unmeasured',docs+'/docs/behavior-monitoring.md',docs+'/Tests/ObserverScenarios.swift',
      repo+'/security/advisories/new',repo+'/projects'])assert.ok(security.includes(text),text)
  assert.equal((security.match(/\/actions\/runs\/\d+\/job\/\d+/g)||[]).length,4)
  assert.ok(security.includes('https://github.com/users/Kit3713/projects/1'))
  assert.ok(help.includes('https://github.com/users/Kit3713/projects/2'))
  for(const number of [24,25,26,27])assert.ok(help.includes('href="'+repo+'/issues/'+number+'"'))
  assert.match(security,/property="og:type" content="article"/)
  assert.match(security,/"@type":"TechArticle"/)
})

test('0.9.7 distinguishes background warnings, temporary checks and forecast limits',async()=>{
  const [privacy,security,forecast,timers,text]=await Promise.all(
    ['/privacy/','/security/','/guides/plan-limits/','/guides/watchdogs/','/llms.txt'].map(async path=>(await get(path)).text()))
  for(const phrase of ['up to 24 hours','30-minute temporary watch','up to 15 minutes','24 files','MCP','within 90 seconds','45 seconds']){
    assert.ok(privacy.includes(phrase) && security.includes(phrase),phrase)
  }
  assert.match(security,/Background checks do not require a fingerprint/)
  assert.match(forecast,/id="forecast-week"/)
  assert.ok(forecast.includes('Forecast check') && forecast.includes('/guides/watchdogs/#balance-back'))
  assert.ok(timers.includes('id="balance-back"') && timers.includes('--watch quota-left'))
  for(const path of ['/widgets/#downloads','/guides/plan-limits/#forecast-week','/security/#private-alerts'])assert.ok(text.includes(path),path)
})

test('every page requests the styles and scripts from this build',async()=>{
  for (const file of ['style.css','site.js']) {
    const bytes=readFileSync(new URL('./dist/'+file,import.meta.url))
    const version=createHash('sha256').update(bytes).digest('hex').slice(0,16)
    const ref='/'+file+'?v='+version
    for (const page of pages) {
      const html=await (await get(page.route)).text()
      assert.ok(html.includes('"'+ref+'"'),page.route+' '+file)
      assert.ok(!html.includes('"/'+file+'"'))
    }
    assert.deepEqual(Buffer.from(await (await get(ref)).arrayBuffer()),bytes)
  }
})

test('the widget gallery pins five companion downloads and keeps developer-only tools separate',async()=>{
  const [home,widgets]=await Promise.all(['/','/widgets/'].map(async path=>(await get(path)).text()))
  assert.ok(home.includes('href="/widgets/#downloads"'))
  assert.ok(widgets.includes('href="#downloads"'))
  const section=widgets.match(/<section [^>]*id="downloads"[^>]*>([\s\S]*?)<\/section>/)?.[1]
  assert.ok(section)
  assert.deepEqual(companions,{
    linuxPanels:'AgentMeter-'+version+'-Linux-Panels.zip',
    terminalKit:'agentmeter-terminal.zip',
    vsix:'agentmeter-status-'+version+'.vsix',
    rainmeter:'AgentMeter-Rainmeter-'+version+'-x64.zip',
    streamDeck:'io.github.kit3713.agentmeter.streamDeckPlugin'
  })
  assert.equal(companionChecksums,'Companion-SHA256SUMS')
  const keys=[...Object.keys(companions),companionChecksums]
  const links=[...section.matchAll(/href="([^"]*\/releases\/download\/[^"]+)"/g)].map(match=>match[1])
  assert.deepEqual(links.sort(),keys.map(download).sort())
  for (const key of keys) {
    assert.equal(download(key),repo+'/releases/download/v'+version+'/'+(companions[key]||companionChecksums))
  }
  for (const source of ['docs/linux-widgets.md','docs/terminal-widgets.md','docs/vscode.md',
    'Integrations/Windows/Rainmeter/README.md','docs/stream-deck.md','docs/powertoys.md',
    'docs/windows-widgets.md','Integrations/Raycast/README.md'])
    assert.ok(section.includes('href="'+repo+'/blob/main/'+source+'"'),source)
  for (const label of ['Setup bundle','Source kit','Skin preview','Plugin preview','Source guides only','CLI access'])
    assert.ok(section.includes(label),label)
  assert.doesNotMatch(widgets,/href="[^"]*(?:\.msix|Raycast-development\.zip)"/i)
})
test('the widget gallery separates synthetic artwork, app captures and example commands',async()=>{
  const [home,widgets,directory]=await Promise.all(['/','/widgets/','/llms.txt'].map(async path=>(await get(path)).text()))
  assert.ok(home.includes('id="widgets"') && home.includes('href="/widgets/#quota-lab"'))
  assert.ok(home.indexOf('id="widgets"')<home.indexOf('id="dashboard-demo"'))
  for(const id of ['desk','plans','waiting','expired','plasma']){
    assert.ok(home.includes('aria-controls="scene-'+id+'"'))
    assert.ok(home.includes('id="scene-'+id+'"'))
  }
  assert.doesNotMatch(widgets,/data-brand="grok"/)
  assert.ok(directory.includes('/widgets/'))
  assert.ok(widgets.includes('href="/widgets/" aria-current="page"'))
  assert.ok(widgets.includes('Desktop · v'+version))
  assert.doesNotMatch(home+widgets,/0\.9\.7 preview|0\.9\.7 examples show work in progress/i)
  assert.ok(widgets.includes('Earlier desktop panels · v0.9.6'))
  for (const text of ['Presentation mode','Activity went quiet','VS Code','Stream Deck','Raycast','Rainmeter',
    'trusted publisher signs the MSIX','/security/#agent-access','/docs/terminal-widgets.md',
    '/widgets/widgetkit-fleet.webp']) assert.ok(widgets.includes(text),text)
  const access=await (await get('/security/')).text()
  assert.ok(access.includes('id="agent-access"') && access.includes('/docs/agent-access.md'))
  assert.ok(widgets.includes('Illustration with sample readings'))
  assert.ok(widgets.includes('href="/logos-license.txt"'))
  assert.equal((widgets.match(/data-brand="split"/g)||[]).length,3)
  for (const example of ['agentmeter glance --machine builder --preset build','agentmeter glance --fleet --json',
    'KDE Plasma','PowerToys','Notifications','Menu percentages','Unknown','Stale'])assert.ok(widgets.includes(example),example)
  for(const file of ['widgets.js','widgets.css']){
    const content=readFileSync(new URL('dist/'+file,import.meta.url))
    const hash=createHash('sha256').update(content).digest('hex').slice(0,16)
    assert.ok(widgets.includes('/'+file+'?v='+hash))
    assert.ok(!home.includes('/'+file+'?v='))
  }
  const art=readFileSync(new URL('dist/widgets/marks.png',import.meta.url))
  assert.equal(art.readUInt32BE(16),4*104)
  assert.equal(art.readUInt32BE(20),14*104)
  assert.ok(art.includes('LobeHub'))
  const script=readFileSync(new URL('dist/widgets.js',import.meta.url),'utf8')
  assert.doesNotMatch(script,/fetch\(|WebSocket|Notification\(|localStorage|sessionStorage|document\.cookie/)
})

test('measurement guide, release methods and package managers are discoverable',async()=>{
  const home=await (await get('/')).text()
  const guide=await (await get('/measurements/')).text()
  for(const s of ['id="lab-coverage"','id="lab-minutes"','5.56 output tokens/J','10%','Windows','macOS','Linux','PSTR','314 GB','50 Wh','12 Wh'])assert.ok(guide.includes(s),s)
  for(const file of ['measurement-audit','audit-quotas','audit-lab','audit-power','audit-storage','audit-fleet','audit-performance','audit-charts-qt','audit-charts-mac']){
    assert.ok(guide.includes(docs+'/docs/'+file+'.md'),file)
    assert.ok(readFileSync(new URL('../docs/'+file+'.md',import.meta.url),'utf8').length>20)
  }
  for(const s of ['brew install --cask kit3713/tap/agentmeter','brew install --formula kit3713/tap/agentmeter-desktop','brew install --formula kit3713/tap/agentmeter-cli','scoop install https://raw.githubusercontent.com/Kit3713/AgentMeter/main/bucket/agentmeter.json','codex plugin marketplace add Kit3713/AgentMeter --ref v'+version,'claude plugin marketplace add Kit3713/AgentMeter#v'+version])assert.ok(home.includes(s),s)
  for(const page of pages){
    const html=await (await get(page.route)).text()
    assert.ok(html.includes('href="/measurements/"'),page.route)
    assert.ok(html.includes('href="https://github.com/Kit3713/homebrew-tap"'),page.route)
    assert.ok(html.includes('href="'+repo+'/wiki"'),page.route)
  }
  assert.equal((await get('/compiler-writes.png')).status,200)
  const index=await (await get('/llms.txt')).text()
  assert.ok(index.includes('/measurements/'))
})
