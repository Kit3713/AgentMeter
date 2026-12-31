const one = selector => document.querySelector(selector)
const many = selector => [...document.querySelectorAll(selector)]
document.documentElement.classList.add('enhanced')
const menu = one('#menu')
function openMenu(open) {
  menu.setAttribute('aria-expanded', open)
  one('#nav').classList.toggle('open', open)
}
menu.onclick = () => openMenu(menu.getAttribute('aria-expanded') !== 'true')
one('#nav').onclick = () => openMenu(false)
document.addEventListener('click', e => {
  if(!e.target.closest('.head')) openMenu(false)
})
document.addEventListener('focusin', e => {
  if(!e.target.closest('.head')) openMenu(false)
})
document.addEventListener('keydown', event => {
  if (event.key === 'Escape' && one('#nav').classList.contains('open')) {
    openMenu(false)
    menu.focus()
  }
})

function choices(selector, change) {
  const buttons = many(selector)
  buttons.forEach((button, i) => button.onclick = () => {
    const selected = change(i)
    buttons.forEach((b, index) => b.setAttribute('aria-pressed', index === selected))
  })
}

// Synthetic readings. Switching computers changes only this local example.
function demo() {
  const names = ['Claude Code','Codex','Antigravity']
  const labels = ['Token traffic','CPU usage','Memory usage']
  const colors = ['#53e5c1','#77a9ff','#ba95ff']
  const profiles = [
    [[12.4,8.2,4.2],[9.6,5.2,3.6],[2.8,2.1,1.3]],
    [[5.9,14.1,2.8],[7.2,34.8,4.1],[1.9,7.1,0.9]],
    [[3.6,4.8,0.7],[6.1,8.2,1.2],[2.4,2.3,0.8]]
  ]
  const trends = [
    [22,30,24,31,47,34,56,36,32,39,50,48,84,62,55,69,45,32,38,35,54,71,53,77,105,64,69,50,48,55,36,45,39,65,74,58,85,94,73,61,76],
    [11,15,11,22,30,21,27,18,17,25,39,29,45,34,40,36,26,19,27,16,31,41,34,53,44,38,25,32,37,24,19,16,27,30,42,36,53,46,50,32,42],
    [5,8,12,5,9,12,10,20,12,9,14,11,26,16,23,13,12,18,7,10,15,21,15,24,34,23,16,12,21,12,9,19,12,15,26,21,18,24,34,21,27]
  ]
  const plot=one('#plot'), graph=one('#graph'), output=one('#plot output')
  let metric=0, range=0, host=0, agent=-1, position=120
  const hours=()=>[1,6,24][range]
  const unit=['K/min','%',' GB']
  const time=i=>{
    const seconds=(86400+15*3600-(120-i)*hours()*30)%86400
    const clock=[Math.floor(seconds/3600),Math.floor(seconds/60)%60]
    if (seconds%60) clock.push(seconds%60)
    return clock.map(v=>String(v).padStart(2,'0')).join(':')
  }
  const compact=n=>Number(n.toFixed(1)).toString()
  const measure=(n,index)=>compact(n)+['M','%',' GB'][index]
  function updateProfile(){
    const profile=profiles[host]
    many('.stats b').forEach((node,k)=>{
      node.textContent=measure(profile[k].reduce((sum,n)=>sum+n,0),k)
    })
    many('.agent').forEach((row,k)=>{
      for(let col=0;col<3;col++) row.children[col+1].textContent=measure(profile[col][k],col)
    })
    one('#host-note').textContent=host===0?'Sample machine':host===1?'Windows · x64':'Linux · CLI'
  }
  // One deterministic half-minute history drives all three time scales.
  // Normalize the token series to the displayed totals since midnight.
  function series(values,k){
    const offset=(host*9+metric*6)%41
    const now=15*120
    const moment=t=>{
      const idx=(t-now+120+4920)/3
      const base=Math.floor(idx)
      const a=values[(base+offset)%41], b=values[(base+1+offset)%41]
      const noise=Math.sin(t*73.5+k*44)*.6+Math.sin(t*2.9+k)*.4
      const shape=(a+(b-a)*(idx-base)+noise*(k?6:12))/values[0]
      const value=profiles[host][metric][k]
      if(metric===2) return value*(.83+.16*Math.sin(t/15+k)+noise*.02)
      if(metric===1) return value*Math.max(.035,shape*.66)
      const local=(t+2880)%2880
      return Math.max(.05,shape)*(local<7*120?.09:local>19*120?.42:1)
    }
    let normal=1
    if(!metric) {
      let sum=0
      for(let t=1;t<=now;t++) sum+=moment(t)
      normal=profiles[host][0][k]*2000/sum
    }
    return Array.from({length:121},(_,i)=>{
      const t=now-(120-i)*hours()
      let value=0
      for(let j=0;j<hours();j++) value+=moment(t-j)
      value*=normal/hours()
      if(metric && i>114) value+=(profiles[host][metric][k]-value)*(i-114)/6
      return value
    })
  }
  let samples=[], maximum=100
  const active=()=>[2,1,0].filter(k=>agent===-1||agent===k)
  const y=n=>100-n/maximum*100
  const spans=items=>items.map(t=>'<span>'+t+'</span>').join('')
  function draw() {
    output.hidden=true
    samples=trends.map(series)
    const high=Math.max(...active().flatMap(i=>samples[i]))
    maximum=[1,2,3,4,6,8,12,16,20,24,32,40,60,80,100,120,160,200].find(v=>v>=high*1.03)||Math.ceil(high/4)*4
    one('#chart-title').textContent=(agent<0?'':names[agent]+' · ')+labels[metric]
    one('#ticks').innerHTML=spans([4,3,2,1,0].map(i=>i ? maximum*i/4+(metric===0?'K':unit[metric]):'0'))
    one('#times').innerHTML=spans([0,30,60,90,120].map(time))
    const grid=[0,25,50,75,100].map(h=>'<path d="M0 '+h+'H600" stroke="#293847" stroke-dasharray="3 5" vector-effect="non-scaling-stroke"/>')
    const lines=active().map(k=>{
      const line=samples[k].map((n,i)=>(i?'L':'M')+(i*5)+' '+y(n).toFixed(2)).join(' ')
      return '<defs><linearGradient id="f'+k+'" x1="0" y1="0" x2="0" y2="1"><stop stop-color="'+colors[k]+'" stop-opacity=".34"/><stop offset="1" stop-color="'+colors[k]+'" stop-opacity=".015"/></linearGradient></defs>'+
        '<path d="'+line+'V100H0Z" fill="url(#f'+k+')"/><path d="'+line+'" fill="none" stroke="'+colors[k]+'" stroke-width="2" stroke-linejoin="round" vector-effect="non-scaling-stroke"/>'
    })
    graph.innerHTML='<svg aria-hidden="true" viewBox="0 0 600 100" preserveAspectRatio="none">'+grid.join('')+lines.join('')+'<g id="cursor"></g></svg>'
    plot.setAttribute('aria-label',one('#chart-title').textContent+', last '+hours()+(hours()===1?' hour':' hours')+(metric===0?', thousands of tokens per minute':'')+'. Use left and right arrow keys to inspect sample values.')
  }
  function inspect(i) {
    position=Math.min(120,Math.max(0,i))
    const x=position*5
    one('#cursor').innerHTML='<path stroke="#d2e5f2" stroke-dasharray="3" d="M'+x+' 0V100"/>'+
      active().map(k=>'<circle fill="'+colors[k]+'" cx="'+x+'" cy="'+y(samples[k][position])+'" r="3"/>').join('')
    output.innerHTML=[time(position),...active().reverse().map(k=>names[k]+' · '+compact(samples[k][position])+unit[metric])].join('<br>')
    output.hidden=false
    const cursor=graph.offsetLeft+position*graph.offsetWidth/120
    const left=position>60?cursor-output.offsetWidth-12:cursor+12
    output.style.left=Math.max(0,Math.min(left,plot.clientWidth-output.offsetWidth))+'px'
  }
  function clear(){output.hidden=true;one('#cursor').replaceChildren()}
  graph.onpointermove=graph.onpointerdown=e=>inspect(Math.round((e.clientX-graph.getBoundingClientRect().left)*120/graph.offsetWidth))
  graph.onpointerleave=plot.onblur=clear
  plot.onkeydown=e=>{
    if(e.key==='Escape') clear()
    if(['ArrowLeft','ArrowRight','Home','End'].includes(e.key)){
      e.preventDefault()
      inspect(e.key==='Home'?0:e.key==='End'?120:position+(e.key==='ArrowLeft'?-1:1))
    }
  }
  choices('.stats button',i=>{metric=i;draw();return i})
  choices('.range button',i=>{range=i;draw();return i})
  choices('.agent',i=>{agent=agent===i?-1:i;draw();return agent})
  choices('.sample-hosts button',i=>{host=i;updateProfile();draw();return i})
  updateProfile()
  draw()
}
function examples(){
  choices('.durations button',i=>{
    const minutes=[30,45,90][i], spare=50-minutes
    one('.forecast').classList.toggle('fits',spare>0)
    one('#plan-result').textContent=spare>0
      ? 'That leaves about '+spare+' minutes at this pace. '+(spare<10?'Allow extra time for retries.':'A short task may fit.')
      : 'That’s '+(-spare)+' minutes short. Split the build or wait for the weekly reset.'
    return i
  })
  const machines=[
    ['19%','21.4 GB','8 MB/s','34 W','Studio Mac · Local. Two agents are active. System power is an estimate.'],
    ['68%','5.2 GB','187 MB/s','91 W','Build PC · Read-only report. A compiler is running. Windows process transfers can include network I/O.'],
    ['42%','9.8 GB','36 MB/s','56 W','Model server · Read-only report. Whisper is running as a service. Its own disk counters are unavailable.']
  ]
  choices('.node-list button',i=>{
    many('.host-data strong, .host-data p').forEach((el,k)=>el.textContent=machines[i][k])
    return i
  })
}
function commands(){
  const cmd=one('#command'), hint=one('#example'), copy=one('#copy')
  const examples=many('.cmds button')
  const label=copy.innerHTML
  let timer
  function show(i){
    cmd.textContent=examples[i].dataset.command
    hint.textContent=examples[i].dataset.summary
    copy.innerHTML=label
    copy.setAttribute('aria-label','Copy command')
    return i
  }
  copy.onclick=async()=>{
    try {await navigator.clipboard.writeText(cmd.textContent);copy.textContent='Copied'}
    catch {
      const selection=getSelection(), r=document.createRange()
      r.selectNodeContents(cmd);selection.removeAllRanges();selection.addRange(r)
      copy.textContent='Select and copy'
    }
    copy.setAttribute('aria-label',copy.textContent)
    one('#copy-status').textContent=copy.textContent
    clearTimeout(timer)
    timer=setTimeout(()=>{
      copy.innerHTML=label
      copy.setAttribute('aria-label','Copy command')
      one('#copy-status').textContent=''
    },2000)
  }
  choices('.cmds button',show)
  show(0)
}
if(one('.monitor')) {demo();commands();examples()}

// Replay the held-out examples in Tests/Portable/QuotaPatternTests.swift.
// An unobserved day cannot be used as evidence that the account was idle.
if(one('.schedules')){
  const examples=[
    [43.6,one('#week-reason').textContent],
    [24,'The previous Tuesdays showed work at the same pace. Both estimates point to 24 hours.'],
    [null,'There is no Tuesday evidence. AgentMeter keeps the recent pace and leaves the personal estimate unavailable.']
  ]
  choices('.schedules button',i=>{
    const [hours,note]=examples[i]
    const meter=one('#week-meter')
    one('#week-eta').textContent=hours?hours+' h':'Unavailable'
    meter.hidden=hours===null
    if(hours){meter.value=hours;meter.textContent=hours+' hours'}
    one('#week-reason').textContent=note
    return i
  })
}

// One minute selector drives both markers. Missing samples keep their
// position on the time axis and never acquire interpolated values.
if (one('#trace-minute')) {
  const control = one('#trace-minute')
  const points = JSON.parse(one('.trace-plot').dataset.readings)
  const gap = one('.trace-gap')
  const initial = control.value
  const cursor = one('#trace-cursor')
  function inspectMinute() {
    const point = points[control.valueAsNumber]
    const x = point.x + '%'
    const missing = point.system == null
    for (const side of ['x1', 'x2']) cursor.setAttribute(side, x)
    for (const key of ['system', 'ai']) {
      const dot = one('#trace-' + key + '-dot')
      dot.setAttribute('visibility', missing ? 'hidden' : 'visible')
      dot.setAttribute('cx', x)
      if (!missing) dot.setAttribute('cy', (100 - point[key]) + '%')
      one('#trace-' + key).textContent = missing ? '—' : point[key] + ' W'
    }
    one('#trace-time').textContent = point.time
    one('#trace-share').textContent = missing ? '—' : point.share + '%'
    const note = missing ? 'No sample. Both readings are unknown.' :
      'The estimated AI share is included in system power.'
    one('#trace-note').textContent = note
    control.setAttribute('aria-valuetext', point.time + ', ' + (missing ? note :
      point.system + ' watts system, ' + point.ai + ' watts estimated for AI, ' + point.share + '%'))
    gap.textContent = missing ? 'Back to ' + points[initial].time : 'Inspect gap'
  }
  control.addEventListener('input', inspectMinute)
  gap.addEventListener('click', () => {
    control.value = points[control.valueAsNumber].system == null ? initial : gap.dataset.gap
    inspectMinute()
  })
  gap.hidden = false
  inspectMinute()
}

if (one('#lab-minutes')) {
  const control = one('#lab-minutes')
  function drawEnergy() {
    const minutes = control.valueAsNumber
    const end = 52 + 378 * minutes / 60
    const quantity = watts => minutes ? (watts * minutes / 60) + ' Wh' : 'Unknown'
    for (const id of ['#lab-observed','#lab-share']) one(id).setAttribute('width',end - 52)
    one('#lab-host-line').setAttribute('d','M52 19H'+end)
    one('#lab-link-line').setAttribute('d','M52 95H'+end)
    one('#lab-stop').setAttribute('d','M'+end+' 10V119')
    one('#lab-system').textContent = quantity(75)
    one('#lab-ai').textContent = quantity(18)
    one('#lab-time').textContent = minutes + ' of 60'
    control.setAttribute('aria-valuetext',minutes+' of 60 minutes observed')
    one('#lab-formula').textContent = minutes ? '75 W × '+minutes+'/60 h = '+quantity(75) : 'No usable samples'
    one('#lab-coverage').textContent = minutes === 0 ? 'The whole hour is missing. This does not establish zero energy use.' :
      (minutes === 60 ? 'The whole hour is covered.' : (60-minutes)+' minutes are missing.')+
      ' The AI estimate is part of the system total.'
  }
  control.addEventListener('input',drawEnergy)
  drawEnergy()
}
for (const button of many('[data-copy-code]')) {
  const snippet = one('#'+button.dataset.copyCode)
  if (!snippet || !navigator.clipboard?.writeText) continue
  button.hidden = false
  button.addEventListener('click',async()=>{
    try {
      await navigator.clipboard.writeText(snippet.textContent)
      button.textContent='Copied'
    } catch {
      const range=document.createRange()
      range.selectNodeContents(snippet)
      const selection=window.getSelection()
      selection.removeAllRanges()
      selection.addRange(range)
      button.textContent='Selected'
    }
    window.setTimeout(()=>{button.textContent='Copy'},2300)
  })
}
