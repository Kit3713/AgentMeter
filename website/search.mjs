import {docs, download, repo, release, version} from './release.mjs'
import {guides, guideURL} from './guides.mjs'

// The portable bundle and Pages build describe the same public installation.
// An independent host can name its own https URL at build time.
const publicSite = new URL(process.env.SITE_URL || 'https://kit3713.github.io/AgentMeter/')
if (publicSite.protocol!=='https:' || publicSite.username || publicSite.password ||
    publicSite.search || publicSite.hash || !publicSite.pathname.endsWith('/') ||
    !/^\/[A-Za-z0-9_.\/-]*$/.test(publicSite.pathname)) {
  throw Error('Expected a public HTTPS SITE_URL with a trailing slash')
}
const publicURL = route => new URL(route.slice(1), publicSite).href
const escapeText = s => s.replaceAll('&','&amp;').replaceAll('<','&lt;').replaceAll('>','&gt;').replaceAll('"','&quot;')

export const pages = [
  {route:'/', file:'home', title:'AgentMeter by Kit3713 · AI task manager for Claude Code and Codex',
    description:'Check Claude Code, Codex and local AI from the menu bar, tray or desktop. Track quotas, CPU, disk writes and power on macOS, Windows and Linux.'},
  {route:'/widgets/',file:'widgets',name:'Widgets',title:'AI usage widgets for Mac, Windows and Linux · AgentMeter',
    description:'Preview Codex, Claude Code and Antigravity quota icons. Explore menu bar, system tray and desktop widgets, KDE, PowerToys and terminal examples.'},
  {route:'/measurements/',file:'measurements',name:'How we measure',title:'How AgentMeter measures AI power, disk writes and token use',
    description:'Check how AgentMeter counts tokens, estimates AI energy and attributes disk writes on macOS, Windows and Linux. Explore a worked example with missing readings.'},
  {route:'/security/',file:'security',name:'Security',title:'AI agent security and monitoring coverage · AgentMeter',
    description:'Check process, connection and configuration snapshots for AI tools. Review private alerts from an approved headless server in Fleet Connect.'},
  {route:'/guides/', file:'guides', name:'Guides', title:'AI usage, privacy, storage and energy guides · AgentMeter',
    description:'Worked examples for monitoring Claude Code, Codex and local models. Check limits, app privacy, disk writes and energy. Set watchdogs and inspect a server.'},
  ...guides.map(g=>({route:guideURL(g), file:'guides/'+g.slug, name:g.short,
    title:g.title+' · AgentMeter', description:g.description, guide:g})),
  {route:'/support/', file:'support', name:'Support', title:'Installation and troubleshooting · AgentMeter',
    description:'Set up AgentMeter for macOS, Windows or Linux. Troubleshoot missing Claude and Codex readings, connect a server and check updates.'},
  {route:'/privacy/', file:'privacy', name:'Privacy', title:'Local history and data sharing · AgentMeter privacy',
    description:'See what AgentMeter stores locally, which connections are optional and how Fleet, agent plugins, update checks and mobile beta access handle data.'},
  {route:'/404.html', file:'404', title:'Page not found · AgentMeter', description:'This page is unavailable.', missing:true}
]

const crumbs = page => page.missing || page.route==='/' ? [] : [
  {name:'AgentMeter', route:'/'},
  ...(page.guide ? [{name:'Guides', route:'/guides/'}] : []),
  {name:page.name, route:page.route}
]
export function breadcrumbs(page){
  const items=crumbs(page)
  if (!items.length) return ''
  return '<nav class="wrap crumbs" aria-label="Breadcrumb"><ol>'+
    items.map((c,i)=>'<li>'+(i===items.length-1 ?
      '<span aria-current="page">'+escapeText(c.name)+'</span>' :
      '<a href="'+c.route+'">'+escapeText(c.name)+'</a>{{icon:chevron}}')+'</li>').join('')+'</ol></nav>'
}

export function searchHead(page){
  if (page.missing) return '<meta name="robots" content="noindex">'
  const url=publicURL(page.route)
  const site=publicURL('/')
  const showcase=page.file==='widgets'||page.file==='home'
  const social=publicURL(showcase?'/widgets/share.png':'/share.png')
  const webID=site+'#website'
  const links=crumbs(page)
  const graph=[
    {'@type':'WebSite','@id':webID,url:site,name:'AgentMeter',inLanguage:'en'},
    {'@type':page.guide?'TechArticle':page.file==='guides'?'CollectionPage':'WebPage',
      '@id':url+'#page',url,name:page.title,description:page.description,
      inLanguage:'en',isPartOf:{'@id':webID},
      ...(page.guide?{headline:page.guide.title,author:{'@type':'Organization',name:'AgentMeter contributors',url:repo},
        image:publicURL(page.guide.image==='storage-chain'?'/storage-chain.png':'/examples/'+page.guide.image+'.webp')}:{})}
  ]
  // Describe the published open-source project. There are no public rating claims.
  if(page.file==='home') {
    graph[1].mainEntity={'@type':'SoftwareSourceCode',name:'AgentMeter',
      description:page.description,codeRepository:repo,version,
      license:repo+'/blob/v'+version+'/LICENSE',isAccessibleForFree:true,programmingLanguage:['Swift','C++','C'],
      runtimePlatform:['macOS','Windows','Linux'],url:site,subjectOf:{'@type':'WebPage',url:release}}
    graph[1].mainEntity.author={'@type':'Person',name:'Kit3713',url:'https://github.com/Kit3713'}
    graph[1].mainEntity.isPartOf={'@id':webID}
    graph.push({'@type':'SoftwareApplication','@id':site+'#app',name:'AgentMeter',url:site,
      description:page.description,softwareVersion:version,applicationCategory:'DeveloperApplication',
      operatingSystem:['macOS','Windows','Linux'],isAccessibleForFree:true,
      downloadUrl:release,offers:{'@type':'Offer',price:'0',priceCurrency:'USD',url:release},
      image:publicURL('/agents.png'),subjectOf:{'@id':publicURL('/measurements/')+'#page'},
      author:{'@type':'Person',name:'Kit3713',url:'https://github.com/Kit3713'}})
  } else if(page.file==='measurements') {
    Object.assign(graph[1],{'@type':'TechArticle',headline:'How we measure AI activity',
      author:{'@type':'Organization',name:'AgentMeter contributors',url:repo},
      image:publicURL('/compiler-writes.png'),about:{'@id':site+'#app'},
      citation:docs+'/docs/measurement-audit.md'})
  } else if(page.file==='security') {
    Object.assign(graph[1],{'@type':'TechArticle',headline:'What can a snapshot miss?',
      author:{'@type':'Organization',name:'AgentMeter contributors',url:repo},
      about:{'@id':site+'#app'},citation:[docs+'/docs/behavior-monitoring.md',docs+'/Tests/ObserverScenarios.swift']})
  } else if (page.file==='guides') {
    graph[1].mainEntity={'@type':'ItemList', itemListElement:guides.map((g,i)=>({
      '@type':'ListItem',position:i+1,name:g.link,url:publicURL(guideURL(g))
    }))}
  }
  if (links.length) graph.push({'@type':'BreadcrumbList',itemListElement:links.map((c,i)=>({
    '@type':'ListItem',position:i+1,name:c.name,item:publicURL(c.route)
  }))})
  const data=JSON.stringify({'@context':'https://schema.org','@graph':graph}).replaceAll('<','\\u003c')
  const imageAlt=showcase?
    'AgentMeter Mac menu bar and desktop panel with sample quotas, one agent waiting and four busy':
    'AgentMeter showing an example of AI agent activity on one computer'
  const og={'site_name':'AgentMeter',url,title:page.title,description:page.description,type:graph[1]['@type']==='TechArticle'?'article':'website',
    image:social,'image:width':'1200','image:height':'630','image:alt':imageAlt}
  const twitter={card:'summary_large_image',title:page.title,description:page.description,image:social,'image:alt':imageAlt}
  return [
    '<link rel="canonical" href="'+escapeText(url)+'">',
    '<meta name="robots" content="max-image-preview:large">',
    '<link rel="ai-catalog" href="/ai-catalog.json" type="application/ai-catalog+json">',
    ...Object.entries(og).map(([k,v])=>'<meta property="og:'+k+'" content="'+escapeText(v)+'">'),
    ...Object.entries(twitter).map(([k,v])=>'<meta name="twitter:'+k+'" content="'+escapeText(v)+'">'),
    '<script type="application/ld+json">'+data+'</script>'
  ].join('\n')
}
export function sitemap(){
  return ['<?xml version="1.0" encoding="UTF-8"?>','<urlset xmlns="http://www.sitemaps.org/schemas/sitemap/0.9">',
    ...pages.filter(p=>!p.missing).map(p=>'  <url><loc>'+escapeText(publicURL(p.route))+'</loc></url>'),
    '</urlset>',''].join('\n')
}
// Only a site served at the root can publish host-wide crawler rules.
export const robots = 'User-agent: *\nAllow: /\nSitemap: '+publicURL('/sitemap.xml')+'\n'

// A directory of public instructions and a downloadable package. No machine
// address, agent session or hosted tool endpoint belongs in either file.
export function textIndex(){
  return [
    '# AgentMeter',
    '',
    '> Free, open-source AI task manager for macOS, Windows and Linux. Desktop and CLI tools report local usage, plan outlooks and machine activity.',
    '',
    'Fleet reports are read-only by default. Detailed reports and changes have separate permissions. The Claude Code and Codex plugins use an installed local CLI. The public website has no access to personal reports.',
    '',
    '## Guides',
    '',
    ...guides.map(g=>'- ['+g.title+']('+publicURL(guideURL(g))+')'),
    '- [How we measure AI activity]('+publicURL('/measurements/')+')',
    '- [Widget gallery, interactive quota icons and terminal examples]('+publicURL('/widgets/')+')',
    '- [Optional panels, terminal tools, VS Code, Rainmeter and Stream Deck]('+publicURL('/widgets/')+'#downloads)',
    '- [Daily quota forecasts and past errors]('+publicURL('/guides/plan-limits/')+'#forecast-week)',
    '- [Background warnings and protected review]('+publicURL('/security/')+'#private-alerts)',
    '- [AI agent security, snapshot coverage and offline tests]('+publicURL('/security/')+')',
    '- [Setup and troubleshooting]('+publicURL('/support/')+')',
    '- [Privacy and sharing]('+publicURL('/privacy/')+')',
    '',
    '## Project and documentation',
    '',
    '- [AgentMeter '+version+' downloads and checksums]('+release+')',
    '- [Command reference]('+docs+'/README.md#dashboard-and-command-line)',
    '- [Claude Code and Codex plugin setup]('+repo+'/blob/main/docs/agent-plugins.md)',
    '- [Measurement definitions]('+docs+'/METRICS.md)',
    '- [Measurement methods, errors and limits]('+docs+'/docs/measurement-audit.md)',
    '- [AgentMeter wiki]('+repo+'/wiki)',
    '- [Installation and first reading]('+repo+'/wiki/Installation)',
    '- [Homebrew tap for macOS and Linux desktops and the Linux CLI](https://github.com/Kit3713/homebrew-tap)',
    '- [Scoop for the Windows app and CLI]('+repo+'/tree/main/bucket)',
    '- [Agent monitoring tool comparison]('+docs+'/docs/competitive-research.md)',
    '- [Fleet permissions]('+docs+'/docs/fleet-coverage.md)',
    '- [Accessibility]('+docs+'/ACCESSIBILITY.md)',
    '- [Research and feature checks]('+docs+'/docs/usage-research-0.9.md)',
    '- [AI activity and privacy evidence]('+docs+'/docs/ai-privacy-research.md)',
    '- [Monitoring limits and synthetic behavior rules]('+docs+'/docs/behavior-monitoring.md)',
    '- [Update Center and verified downloads]('+docs+'/docs/verified-updates.md)',
    '- [Power readings and gaps]('+docs+'/docs/power.md#when-watts-are-missing)',
    '- [Release verification]('+repo+'/blob/main/docs/verification-'+version+'.md)',
    ''
  ].join('\n')
}

export function pluginCatalog(mcp){
  return JSON.stringify({specVersion:'1.0',entries:[{
    '@context':'https://agenticresourcediscovery.org/context/v1',
    identifier:'urn:air:kit3713.github.io:AgentMeter:plugins',
    type:'application/agent-plugins+zip',
    displayName:'AgentMeter for Claude Code and Codex',
    version,
    url:download('plugins'),
    description:'Local usage, plan, resource, energy and watchdog tools for Claude Code and Codex. Requires the AgentMeter CLI on PATH. Fleet data depends on existing permissions.',
    representativeQueries:[
      'Which of my plan limits could interrupt a build first?',
      'How much energy did local AI use today?',
      'Can I get a timer alert when my Claude weekly usage reaches 80%?'
    ]
  },{
    identifier:'urn:air:kit3713.github.io:AgentMeter:mcp',
    type:'application/mcp-server+json',
    displayName:mcp.title,
    description:mcp.description,
    version:mcp.version,
    data:mcp
  }]},null,2)+'\n'
}
