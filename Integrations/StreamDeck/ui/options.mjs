// Shared with the property inspector. Settings select fixed readings, never commands.
export const topics = {
  attention: {name: 'Needs attention', metrics: {
    'agents.waiting': 'Waiting', 'agents.busy': 'Busy', 'timers.expired': 'Expired timers',
    'timers.active': 'Active timers', 'timers.next': 'Next timer'}},
  quota: {name: 'Plan limits', metrics: {
    plan: 'Remaining allowance', forecast: 'Estimated time left', 'quota.reset': 'Reset of lowest allowance'}},
  build: {name: 'Build activity', metrics: {
    'ai.cpu': 'AI CPU', 'ai.memory': 'AI memory', io: 'Writes or Windows transfers',
    children: 'Child writes or Windows transfers', 'ai.power': 'Estimated AI power', 'system.power': 'System power'}},
  local: {name: 'Local AI', metrics: {
    'local.runtimes': 'Runtimes', 'local.cpu': 'Local AI CPU', 'local.memory': 'Local AI memory',
    'local.power': 'Estimated local power', 'local.tokens': 'Local tokens'}},
  fleet: {name: 'Fleet coverage', metrics: {
    'fleet.reporting': 'Computers reporting', 'fleet.total': 'Computers', 'agents.waiting': 'Waiting',
    'agents.busy': 'Busy', 'timers.expired': 'Expired timers', 'ai.power': 'Estimated AI power'}}
}
export const palettes = ['Black and white', 'Gray', 'Mint', 'Sky', 'Amber', 'High contrast']
export const providers = ['Codex', 'Claude', 'AG Gemini', 'AG Claude/GPT']
export const defaults = Object.freeze({
  scope:'local', machine:'', preset:'attention', metric:'auto', provider:'any',
  minutes:'any', palette:'0', percent:true, press:'refresh'
})

export function options(raw = {}) {
  if (!raw || typeof raw !== 'object' || Array.isArray(raw)) return null
  const s = Object.fromEntries(Object.entries(defaults).map(([key, value]) =>
    [key, Object.hasOwn(raw, key) ? raw[key] : value]))
  if (!Object.keys(defaults).every(key => typeof s[key] === typeof defaults[key]) ||
      !['local', 'machine', 'fleet'].includes(s.scope) || !Object.hasOwn(topics, s.preset) ||
      (s.metric !== 'auto' && !Object.hasOwn(topics[s.preset].metrics, s.metric)) ||
      !['any', '300', '10080'].includes(s.minutes) || !['refresh','cycle','none'].includes(s.press) ||
      !/^[0-5]$/.test(s.palette) || !/^(?:any|[0-3])$/.test(s.provider)) return null
  if (s.scope === 'machine') {
    if (!/^[a-zA-Z0-9][a-zA-Z0-9_-]{0,31}$/.test(s.machine)) return null
  } else s.machine = ''
  return s
}

export function cycle(settings) {
  const list = Object.keys(topics)
  return {...settings, preset:list[(list.indexOf(settings.preset)+1) % list.length], metric:'auto'}
}
