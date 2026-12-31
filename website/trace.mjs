// Synthetic one-minute samples. Keep the first render available to readers
// without JavaScript. Each marker, line and value uses the same coordinates.
const samples = [
  [28, 6], [30, 7], [26, 4], [37, 10], [48, 19], [45, 15], [72, 33], [62, 25],
  [68, 30], [42, 16], [35, 10], [44, 9], null, null, null, [32, 8], [44, 13],
  [40, 10], [63, 22], [57, 16], [65, 13], [75, 18], [69, 28], [80, 41],
  [92, 56], [79, 42], [81, 43], [61, 25], [57, 23], [38, 13], [33, 9]
]
const point = (values, minute) => {
  const x = 100 * minute / (samples.length - 1)
  const time = '10:' + String(minute).padStart(2, '0')
  if (!values) return {time, x}
  const [system, ai] = values
  const share = Math.round(1000 * ai / system) / 10
  return {time, x, system, ai, share}
}
const readings = samples.map(point)
const selected = 21

function series(key) {
  const runs = []
  for (const [i, value] of readings.entries()) {
    if (value[key] == null) continue
    if (readings[i - 1]?.[key] == null) runs.push([])
    runs.at(-1).push([value.x, 100 - value[key]])
  }
  return runs.map(run => {
    const line = 'M' + run.join('L')
    const area = line + 'V100H' + run[0][0] + 'Z'
    return '<path d="' + area + '" fill="url(#trace-' + key + '-fill)"/>' +
      '<path d="' + line + '" class="trace-line trace-' + key + '" vector-effect="non-scaling-stroke"/>'
  }).join('')
}

export function powerTrace() {
  const reading = readings[selected]
  const gap = readings.findIndex(p => p.system == null)
  const left = readings[gap - 1].x
  const right = readings.find((p, i) => i > gap && p.system != null).x
  return `<div class="trace-values">
      <p>System<strong id="trace-system">${reading.system} W</strong></p>
      <p>AI estimate<strong id="trace-ai">${reading.ai} W</strong></p>
      <p>AI share<strong id="trace-share">${reading.share}%</strong></p>
    </div>
    <div class="trace-frame">
      <div class="trace-axis" aria-hidden="true"><span>100 W</span><span>50</span><span>0</span></div>
      <div class="trace-field">
        <svg aria-hidden="true" class="trace-plot" width="100%" height="100%" data-readings='${JSON.stringify(readings)}'>
          <defs>
            <linearGradient id="trace-system-fill" x2="0" y2="1"><stop stop-color="#62adff" stop-opacity=".42"/><stop offset="1" stop-color="#428ffa" stop-opacity=".02"/></linearGradient>
            <linearGradient id="trace-ai-fill" x2="0" y2="1"><stop stop-color="#54e8c4" stop-opacity=".42"/><stop offset="1" stop-color="#37ebbd" stop-opacity=".04"/></linearGradient>
            <pattern id="trace-missing" width="7" height="7" patternUnits="userSpaceOnUse"><path d="M-1 1L1 -1M0 7L7 0M6 8L8 6" stroke="#8aa3bf" stroke-opacity=".33"/></pattern>
          </defs>
          <rect x="${left}%" width="${right-left}%" height="100%" fill="url(#trace-missing)"/>
          <svg width="100%" height="100%" viewBox="0 0 100 100" preserveAspectRatio="none">
            <path d="M0 0H100M0 25H100M0 50H100M0 75H100M0 100H100" fill="none" stroke="#344655" stroke-width="1" vector-effect="non-scaling-stroke"/>
            ${series('system')}${series('ai')}
          </svg>
          <line id="trace-cursor" x1="${reading.x}%" x2="${reading.x}%" y2="100%" stroke="#cad7e6" stroke-width="1.25"/>
          <circle id="trace-system-dot" cx="${reading.x}%" cy="${100-reading.system}%" r="5" fill="#5daaff" stroke="#ecf7ff" stroke-width="2"/>
          <circle id="trace-ai-dot" cx="${reading.x}%" cy="${100-reading.ai}%" r="5" fill="#37cba4" stroke="#e2fff8" stroke-width="2"/>
        </svg>
        <input id="trace-minute" type="range" min="0" max="${readings.length-1}" step="1" value="${selected}" aria-label="Inspect a minute of the example power chart" aria-describedby="trace-note">
      </div>
      <div class="trace-times" aria-hidden="true">${readings.filter((_, i) => i % 10 === 0).map(p=>'<span>'+p.time+'</span>').join('')}</div>
    </div>
    <div class="trace-caption" aria-live="polite" aria-atomic="true">
      <span id="trace-time">${reading.time}</span>
      <span id="trace-note">The estimated AI share is included in system power.</span>
      <button class="trace-gap" type="button" data-gap="${gap+1}" hidden>Inspect gap</button>
    </div>`
}
