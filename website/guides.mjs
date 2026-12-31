// The guide index, related reading, breadcrumbs and sitemap share these routes.
export const guides = [
  {
    slug:'plan-limits', short:'Plan limits', icon:'gauge',
    title:'How long will my Codex or Claude Code quota last?',
    description:'Compare five-hour and weekly limits, find which one could interrupt a task first and see when to use an earlier estimate.',
    link:'Will my plan last through a build?',
    blurb:'Check a 90-minute job against two limits and explain a sudden change.',
    image:'outlook', width:1305, height:314,
    alt:'Example Claude plan with 26% of the five-hour balance left and 64% of the weekly balance left.',
    caption:'Sample plan. Recent work points to an earlier limit than the usual schedule.'
  },
  {
    slug:'watchdogs', short:'Watchdog timers', icon:'clock',
    title:'How to set a Claude Code weekly usage alert',
    description:'Set an alert at 80% of your weekly Claude allowance, reconnect after a timeout and use a second watchdog to catch a spike in usage.',
    link:'Can Claude alert me at 80%?',
    blurb:'Run a watchdog in the background and reconnect if your terminal closes.',
    image:'watchdog', width:750, height:630,
    alt:'AgentMeter rule editor set to watch for at least 20,000 Local AI tokens per minute for 15 minutes.',
    caption:'Sample desktop rule. Local AI can use a sustained rate in place of a subscription limit.'
  },
  {
    slug:'agent-storage', short:'Agent storage', icon:'drive',
    title:'AI agent disk writes, folder growth and SSD wear',
    description:'Trace a build to its compiler, compare folder scans and check what an SSD can tell you about an AI coding agent’s disk activity.',
    link:'Why did my agent fill the disk?',
    blurb:'Separate files that stayed on disk from repeated writes and drive wear.',
    image:'storage-chain', alt:'Sample chain from Claude through xcodebuild to clang.',
    caption:'Sample build chain. A compiler may write more than the agent that started it.'
  },
  {
    slug:'power', short:'Power and energy', icon:'bolt',
    title:'How much electricity does a local AI model use?',
    description:'Compare watt-hours per completed task, check for missing samples and separate the estimated power of a local model from the rest of the computer.',
    link:'How much energy did that task use?',
    blurb:'Compare two local models by watt-hours for each completed task.',
    image:'power', width:2020, height:760,
    alt:'Example power chart showing 12.6 watt-hours on the host and an estimated AI share of 3.47 watt-hours.',
    caption:'Sample reading. Only 16 minutes of the hour have evidence. The missing 44 minutes are excluded.'
  },
  {
    slug:'ai-privacy', short:'AI app privacy', icon:'lock',
    title:'How to check AI agent activity and permissions',
    description:'Check recorded AI tool calls, web searches and local model activity on macOS, Windows and Linux. Learn what an open connection can tell you.',
    link:'Did my AI agent send anything off this computer?',
    blurb:'Compare saved rules, network observations and reported requests.',
    image:'ai-privacy', width:2048, height:1420,
    alt:'Claude activity example showing five web searches, seven page fetches and 24 tool calls with separate reporting counts.',
    caption:'Synthetic example. Some responses omit search and page counts. The same action can appear in several rows.'
  },
  {
    slug:'fleet', short:'Fleet and servers', icon:'fleet',
    title:'How to monitor AI on a headless Linux server',
    description:'Run a single CLI collector, switch machines in AgentMeter and investigate missing process activity with read-only Fleet reports.',
    link:'Where is my Linux server’s activity?',
    blurb:'Connect one reporter, inspect a service and compare days across computers.',
    image:'days', width:1780, height:1220,
    alt:'Day history in Fleet with a combined column and separate token totals for four example computers.',
    caption:'Sample Fleet history. A dash identifies missing data. Each computer keeps its own history.'
  }
]
export const guideURL = guide => '/guides/'+guide.slug+'/'

export function guideList(entries=guides){
  return '<div class="guide-list">'+entries.map(g=>`
    <a href="${guideURL(g)}">
      <span class="glyph">{{icon:${g.icon}}}</span>
      <span><strong>${g.link}</strong><span>${g.blurb}</span></span>
      {{icon:arrow}}
    </a>`).join('')+'</div>'
}

export function related(guide){
  const next = (guides.indexOf(guide)+1) % guides.length
  return `<aside class="wrap related" aria-label="Related guides">
    <div class="kicker">Keep exploring</div>
    ${guideList([guides[next],guides[(next+1)%guides.length]])}
    <div class="actions"><a class="button primary" href="/#download">{{icon:download}} Get AgentMeter</a>
    <a href="/guides/" class="text-link">All guides {{icon:arrow}}</a></div>
  </aside>`
}
