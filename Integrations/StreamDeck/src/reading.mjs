import {options, providers} from '../ui/options.mjs'

export const MAX_LINE = 16384
export const PERIOD = 15
const labels = {
  'agents.waiting':'Waiting', 'agents.busy':'Busy', 'timers.expired':'Expired',
  'timers.active':'Timers', 'timers.next':'Deadline', 'quota.left':'Quota',
  'quota.reset':'Reset', 'ai.cpu':'AI CPU', 'ai.memory':'AI RAM',
  'ai.writes':'AI writes', 'children.writes':'Child writes',
  'ai.transfers':'Win xfer', 'children.transfers':'Child xfer',
  'ai.power':'AI W est', 'local.power':'Local W est', 'system.power':'System W',
  'local.cpu':'Local CPU', 'local.memory':'Local RAM', 'local.tokens':'Local tokens',
  'local.runtimes':'Runtimes', 'fleet.reporting':'Reporting', 'fleet.total':'Computers'
}
const states = {denied:'Denied', unavailable:'No data', stale:'Expired', loading:'Checking', invalid:'Settings', install:'Check app'}
export const host = s => s.scope === 'machine' ? s.machine : s.scope === 'fleet' ? 'Fleet' : 'Local'
export const streamKey = s => [s.scope, s.machine.toLowerCase(), s.preset].join(':')
export function argsFor(raw) {
  const s = options(raw)
  if (!s) throw Error('Invalid key settings')
  const target = s.scope === 'machine' ? ['--machine', s.machine] : s.scope === 'fleet' ? ['--fleet'] : []
  return ['glance','--preset',s.preset,...target,'--json','--watch','--interval',String(PERIOD)]
}

function check(ok) { if (!ok) throw Error('Unsupported saved reading') }
function text(value, limit) {
  check(typeof value === 'string' && Buffer.byteLength(value) <= limit && !/[\p{Cc}\p{Cf}\p{Zp}\p{Zl}]/u.test(value))
  return value
}
const time = t => Number.isSafeInteger(t) && t > 0 && t <= 4102444800

// Always discard ineligible fields. A previously visible key cannot supply a
// default for a missing reporter, revoked grant or expired quota window.
export function reading(line, settings, now) {
  check(Buffer.byteLength(line) <= MAX_LINE)
  const r = JSON.parse(line)
  check(r?.schema === 1 && r.scope === settings.scope && r.source === 'cached' && r.preset === settings.preset)
  if (r.state === 'denied' || r.state === 'unavailable') return {state:r.state}
  const expected = settings.scope === 'machine' ? settings.machine : '@' + settings.scope
  check(text(r.host,32).toLowerCase() === expected.toLowerCase())
  const at = r.observedAt
  check(at == null || (time(at) && at <= now+10))
  check(['fresh','partial','stale'].includes(r.state))
  if (r.state === 'stale' || !time(r.validUntil) || r.validUntil <= now) return {state:'stale',at}
  check(Array.isArray(r.metrics) && r.metrics.length <= 8 && Array.isArray(r.quotas) && r.quotas.length <= 32)
  const metrics = r.metrics.flatMap(row => {
    if (!Object.hasOwn(labels, row?.id)) return []
    return [{id:row.id, label:text(row.label,64), text:text(row.text,80)}]
  })
  let until = r.validUntil
  const quotas = r.quotas.map(q => {
    check((q.provider == null || (Number.isInteger(q.provider) && q.provider >= 0 && q.provider <= 4)) &&
          Number.isFinite(q.leftPct) && q.leftPct >= 0 && q.leftPct <= 100 &&
          (q.minutes === 300 || q.minutes === 10080) && time(q.reset))
    until = Math.min(until, q.reset)
    let forecast
    if (q.forecast && time(q.forecastUntil) && q.forecastUntil > now) {
      forecast = text(q.forecast,80)
      until = Math.min(until,q.forecastUntil)
    }
    return {provider:q.provider, label:text(q.label,80), left:q.leftPct, minutes:q.minutes, reset:q.reset, forecast}
  })
  if (until <= now) return {state:'stale',at}
  return {state:r.state, at, until, metrics, quotas, title:text(r.title,96), waitingComplete:r.waitingComplete === true}
}

function percent(left) {
  if (left > 0 && left < 1) return '<1%'
  if (left < 100 && left > 99) return '>99%'
  return Math.round(left*10)/10 + '%'
}

export function display(frame, settings, now) {
  const s = settings ?? {}
  if (!settings) frame = {state:'invalid'}
  if (frame.until <= now) frame = {state:'stale', at:frame.at}
  const age = time(frame.at) ? Math.max(0,now-frame.at) : null
  const state = frame.state
  const owner = settings ? host(s) : 'AgentMeter'
  const context = [owner, 'cached', state, age === null ? 'age unknown' : age+'s old at update'].join(' · ')
  const result = {owner, state, age, palette:Number(s.palette ?? 0)}
  const plan = s.preset === 'quota' && s.metric !== 'quota.reset'
  const fallback = plan && s.provider !== 'any' ? Number(s.provider) : null
  function missing(title) {
    return {...result, label:'AgentMeter', title, accessible:context+' · '+title,
            provider:fallback, left:state === 'stale' ? -2 : -1}
  }
  if (Object.hasOwn(states, state)) return missing(states[state])
  if (plan) {
    const q = frame.quotas.find(item => (s.provider === 'any' || item.provider === Number(s.provider)) &&
                                         (s.minutes === 'any' || item.minutes === Number(s.minutes)))
    if (!q) return missing('No plan')
    const period = q.minutes === 300 ? '5h' : '7d'
    const name = providers[q.provider] ?? 'Plan'
    let title = (s.percent ? percent(q.left)+' ' : '') + period
    if (s.metric === 'forecast') {
      title = q.forecast === 'Likely to reset first' ? 'Reset likely' :
              q.forecast === 'Limit reached' ? 'At limit' : q.forecast?.replace(/ left$/,'') ?? 'No ETA'
    } else if (q.left <= 10) title = '! '+title
    return {...result, label:name, provider:q.provider, left:q.left, low:q.left <= 10,
      title,accessible:context+' · '+q.label+' · '+period+' · '+percent(q.left)+' remaining · reset '+
        new Date(q.reset*1000).toISOString()+' · '+(q.forecast ?? 'No current estimate')}
  }
  if (s.metric === 'auto' && frame.title === 'No AI detected') return missing('No AI')
  let metric
  if (s.metric === 'auto') {
    // The attention preset promotes expired timers, waits and busy agents.
    // Match the complete headline so counts of 1 and 10 cannot be confused.
    const names = {'agents.waiting':['waiting','verified wait','verified waits'],
      'timers.expired':['expired'], 'agents.busy':['busy']}
    metric = frame.metrics.find(m => names[m.id]?.some(name => m.text+' '+name === frame.title)) ?? frame.metrics[0]
  }
  else {
    const ids = ({io:['ai.transfers','ai.writes'], children:['children.transfers','children.writes']})[s.metric] ?? [s.metric]
    metric = frame.metrics.find(m => ids.includes(m.id))
  }
  if (!metric) return missing('No data')
  let title = metric.text, label = labels[metric.id]
  if (metric.id === 'fleet.reporting') {
    const total = frame.metrics.find(m => m.id === 'fleet.total')
    if (total) title += '/'+total.text
  }
  if (metric.id === 'system.power' && metric.label.startsWith('Estimated')) label = 'System W est'
  if (metric.id === 'agents.waiting' && !frame.waitingComplete) label = 'Seen waits'
  const full = label === 'Seen waits' ? 'Verified waits only' : metric.label
  return {...result, label, title, accessible:context+' · '+full+' · '+title}
}
