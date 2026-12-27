import {readFileSync, writeFileSync, mkdirSync, rmSync, copyFileSync} from 'node:fs'
import {fileURLToPath} from 'node:url'
import {version, repo, release, download, mobile, betaLinks, testFlight, testFlightApproved, playTest} from './release.mjs'
import {headers} from './headers.mjs'

process.chdir(fileURLToPath(new URL('.', import.meta.url)))
// Use an empty prefix for standalone hosting. GitHub project sites live below /repo/.
const base = process.env.SITE_BASE || ''
const previewDocs = repo + '/blob/feature/swift-parity'
if (base && !/^\/[A-Za-z0-9_-][A-Za-z0-9_.-]*$/.test(base)) throw Error('Expected SITE_BASE=/repository')
const read = f => readFileSync(f, 'utf8')
rmSync('dist', {force:true, recursive:true})
mkdirSync('dist/fonts', {recursive:true})
for (const file of ['site.js','waves.svg','style.css','fonts/Inter-LICENSE.txt',
  ...[400,500,600,700].map(weight=>'fonts/inter-latin-'+weight+'-normal.woff2')
]) copyFileSync('static/'+file,'dist/'+file)
for (const [file, name] of [
  ['Packaging/AgentMeter.png','icon.png'],['Desktop/screenshots/windows-agents.png','agents.png'],
  ['Phone/docs/iphone-fleet.png','fleet.png'],['Phone/docs/iphone-models.png','models.png'],
  ['Logos/LICENSE','logos-license.txt'],['LICENSE','license.txt'],
  ...['claude','codex','antigravity','gemini','grok'].map(n => ['Logos/'+n+'.svg',n+'.svg'])
]) copyFileSync('../'+file,'dist/'+name)
copyFileSync('icons.svg','dist/icons.svg')
const pages = [
  ['home','AgentMeter — Task Manager for AI','Track AI agent tokens, costs, quotas, CPU, memory and disk activity. Open-source desktop apps and CLI for macOS, Windows and Linux.'],
  ['support','Support · AgentMeter','Installation, usage troubleshooting, fleet setup and community support.'],
  ['privacy','Privacy · AgentMeter','How AgentMeter handles local usage history, shared reports and mobile data.'],
  ['404','Page not found · AgentMeter','This page is unavailable.']
]
for (const [page,title,description] of pages) {
  const body = page === '404' ? '<section class="wrap prose"><div class="kicker">404</div><h1>Page not found</h1><a href="/">Back to AgentMeter</a></section>' : read(page+'.html')
  const params = {title, description, v:version, repo, release, previewDocs, ...mobile, ...betaLinks(testFlight,playTest,testFlightApproved)}
  const content = body.replace('{{playSignup}}', () => playTest ? '' : read('play-signup.html'))
  const html = read('layout.html').replace('{{body}}',content).replace(/{{([^}]+)}}/g,(_,key)=>{
    if (key.startsWith('icon:')) return '<svg aria-hidden="true" class="ico"><use href="/icons.svg#'+key.slice(5)+'"/></svg>'
    if (key.startsWith('file:')) return download(key.slice(5))
    if (!Object.hasOwn(params,key)) throw Error('Unknown placeholder '+key)
    return params[key]
  })
  .replace(/(href|src)="\/(?!\/)/g, '$1="'+base+'/')
  const path = page==='home' ? 'index' : page==='404' ? '404' : page+'/index'
  mkdirSync('dist/'+path.split('/').slice(0,-1).join('/'), {recursive:true})
  writeFileSync('dist/'+path+'.html',html)
}
if (base) {
  writeFileSync('dist/style.css',read('static/style.css').replace(/url\(\/(?!\/)/g,'url('+base+'/'))
} else writeFileSync('dist/_headers','/*\n'+Object.entries(headers).map(([k,v])=>'  '+k+': '+v).join('\n')+'\n')
console.log('Built AgentMeter site in website/dist for v'+version)
