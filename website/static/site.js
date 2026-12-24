const one = selector => document.querySelector(selector)
const many = selector => [...document.querySelectorAll(selector)]
const menu = one('#menu')
function openMenu(open) {
  menu.setAttribute('aria-expanded', open)
  one('nav').classList.toggle('open', open)
}
menu.onclick = () => openMenu(menu.getAttribute('aria-expanded') !== 'true')
one('nav').onclick = () => openMenu(false)
document.addEventListener('keydown', event => {
  if (event.key === 'Escape' && one('nav').classList.contains('open')) {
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

// The demo never reads real measurements. Deterministic samples keep the preview
// stable while visitors inspect a point, toggle series, or change the time span.
function demo() {
  const names = ['Claude Code','Codex','Antigravity']
  const labels = ['Token traffic','CPU usage','Memory usage']
  const max = [120, 24, 4]
  const unit = ['K','%',' GB']
  const colors = ['#52e9c2','#69adff','#ae91ff']
  const trends = [
    [22,30,24,31,47,34,56,36,32,39,50,48,84,62,55,69,45,32,38,35,54,71,53,77,105,64,69,50,48,55,36,45,39,65,74,58,85,94,73,61,76],
    [11,15,11,22,30,21,27,18,17,25,39,29,45,34,40,36,26,19,27,16,31,41,34,53,44,38,25,32,37,24,19,16,27,30,42,36,53,46,50,32,42],
    [5,8,12,5,9,12,10,20,12,9,14,11,26,16,23,13,12,18,7,10,15,21,15,24,34,23,16,12,21,12,9,19,12,15,26,21,18,24,34,21,27]
  ]
  const endValues = [[76,42,27],[9.6,5.2,3.6],[2.8,2.1,1.3]]
  const plot = one('#plot'), graph = one('#graph'), output = one('output')
  let metric=0, range=0, agent=-1, position=120
  const hours=()=>[1,6,24][range]
  const time=i=>{
    const minutes=(1440+15*60-(120-i)*hours()/2)%1440
    return String(Math.floor(minutes/60)).padStart(2,'0')+':'+String(Math.floor(minutes%60)).padStart(2,'0')
  }
  const series = (values,k) => Array.from({length:121},(_,i)=>{
    const a=Math.floor(i/3), b=Math.min(a+1,40)
    const sample=j=>values[(j+range*11+metric*6)%41]
    const noise=Math.sin(i*73.5+k*44)*.6+Math.sin(i*2.9+k)*.4
    const v=sample(a)+(sample(b)-sample(a))*(i%3)/3+noise*(k?5:10)
    let y=metric===2 ? endValues[metric][k]*(.83+.16*Math.sin(i/15+k+range)+noise*.02) : Math.max(2,v)*max[metric]/120
    if (metric && i>114) y+=(endValues[metric][k]-y)*(i-114)/6
    return y
  })
  let samples=[]
  const format=v=>v.toFixed(1).replace(/\.0$/,'')+unit[metric]
  const y=n=>100-n/max[metric]*100
  const active=()=>[2,1,0].filter(k=>agent===-1||agent===k)
  const spans=items=>items.map(t=>'<span>'+t+'</span>').join('')
  function draw() {
    output.hidden=true
    samples=trends.map(series)
    one('#chart-title').textContent=(agent<0?'':names[agent]+' · ')+labels[metric]
    one('#ticks').innerHTML=spans([4,3,2,1,0].map(i=>i ? (max[metric]*i/4)+unit[metric]:'0'))
    one('#times').innerHTML=spans([0,30,60,90,120].map(time))
    const grid=[0,25,50,75,100].map(h=>'<path d="M0 '+h+'H600" stroke="#29303d" stroke-dasharray="4 4" vector-effect="non-scaling-stroke"/>')
    const lines=active().map(k=>{
      const line=samples[k].map((n,i)=>(i?'L':'M')+(i*5)+' '+y(n).toFixed(2)).join(' ')
      return '<defs><linearGradient id="f'+k+'" x1="0" y1="0" x2="0" y2="1"><stop stop-color="'+colors[k]+'" stop-opacity=".25"/><stop offset="1" stop-color="'+colors[k]+'" stop-opacity=".01"/></linearGradient></defs>'+
        '<path d="'+line+'V100H0Z" fill="url(#f'+k+')"/><path d="'+line+'" fill="none" stroke="'+colors[k]+'" stroke-width="2" stroke-linejoin="round" vector-effect="non-scaling-stroke"/>'
    })
    graph.innerHTML='<svg aria-hidden="true" viewBox="0 0 600 100" preserveAspectRatio="none">'+grid.join('')+lines.join('')+'<g id="cursor"></g></svg>'
    plot.setAttribute('aria-label',one('#chart-title').textContent+', last '+hours()+' hours. Use arrow keys for sample values.')
  }
  function inspect(i) {
    position=Math.min(120,Math.max(0,i))
    const x=position*5
    one('#cursor').innerHTML='<path stroke="#d2e5f2" stroke-dasharray="3" d="M'+x+' 0V100"/>'+
      active().map(k=>'<circle fill="'+colors[k]+'" cx="'+x+'" cy="'+y(samples[k][position])+'" r="3"/>').join('')
    output.innerHTML=[time(position),...active().reverse().map(k=>names[k]+' · '+format(samples[k][position]))].join('<br>')
    output.hidden=false
    const left=graph.offsetLeft+position*graph.offsetWidth/120
    output.style.left=(position>60?left-output.offsetWidth-9:left+9)+'px'
  }
  function clear(){ output.hidden=true; one('#cursor').replaceChildren() }
  graph.onpointermove=graph.onpointerdown=e=>inspect(Math.round((e.clientX-graph.getBoundingClientRect().left)*120/graph.offsetWidth))
  graph.onpointerleave=plot.onblur=clear
  plot.onkeydown=e=>{
    if(e.key==='Escape') clear()
    if(['ArrowLeft','ArrowRight'].includes(e.key)) {e.preventDefault();inspect(position+(e.key==='ArrowLeft'?-1:1))}
  }
  choices('.stats button',i=>{metric=i;draw();return i})
  choices('.range button',i=>{range=i;draw();return i})
  choices('.agent',i=>{agent=agent===i?-1:i;draw();return agent})
  draw()
}

function commands(){
  const cmd=one('#command'), hint=one('#example'), copy=one('#copy')
  const examples=[
    ['agentmeter --help','List commands and filters for your installed version.'],
    ['agentmeter query --since 15m --by session --metric uncached --limit 3','Rank sessions by tokens excluding cache reads over the last 15 minutes.'],
    ['agentmeter.exe --json --by agents --view attention --compact','Check which sessions need attention while the dashboard is running.'],
    ['agentmeter --json --by agents --view attention --compact','Use the CLI on your PATH to check sessions that need attention.']
  ]
  const label=copy.innerHTML
  let timer
  function show(i){
    cmd.textContent=examples[i][0]
    hint.textContent=examples[i][1]
    copy.innerHTML=label
    return i
  }
  copy.onclick=async()=>{
    try {await navigator.clipboard.writeText(cmd.textContent);copy.textContent='Copied'}
    catch {
      const selection=getSelection(), r=document.createRange()
      r.selectNodeContents(cmd);selection.removeAllRanges();selection.addRange(r)
      copy.textContent='Select and copy'
    }
    clearTimeout(timer)
    timer=setTimeout(()=>copy.innerHTML=label,2000)
  }
  choices('.cmds button',show)
  show(0)
}
if(one('.monitor')) {demo();commands()}
