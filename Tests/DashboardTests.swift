import SwiftUI

// Run the real dashboard state and background history reader with a temporary HOME.
// No application delegate, provider login, polling or desktop windows are started.
@main struct DashboardTests {
  static func settle(_ state:Store) {
    let deadline = Date().addingTimeInterval(8)
    while state.loading && Date() < deadline { RunLoop.main.run(until:Date().addingTimeInterval(0.01)) }
    precondition(!state.loading && state.period.notice.isEmpty)
  }
  static func main() throws {
    let fixture = URL(fileURLWithPath:CommandLine.arguments[1]).resolvingSymlinksInPath()
    precondition(home.resolvingSymlinksInPath().path == fixture.path)
    try ensureSupport()
    var interval = Load(t:100, seconds:10, cores:8, physical:1000, systemCPU:nil, swap:nil,
      thermal:"Unknown", diskRead:nil, diskWrite:nil, direct:nil, children:nil, other:nil, visible:0, sampled:0)
    interval.runtimeObservedSeconds=0
    var pieces = Array(repeating:interval,count:6)
    pieces[0].runtimeObservedSeconds=10
    pieces[0].runtimeCPU=100
    let sparse = Collector.average(pieces)
    precondition(sparse.runtimeCPU==100 && sparse.runtimeObservedSeconds==10 && sparse.seconds==60)
    for i in 1..<6 { pieces[i].runtimeObservedSeconds=10; pieces[i].runtimeCPU=0 }
    let full = Collector.average(pieces)
    precondition(full.runtimeObservedSeconds==60 && abs((full.runtimeCPU ?? 0)*0.6-10)<0.001)
    let pricing = PriceEditor()
    pricing.select("claude-opus-5-6")
    precondition(pricing.values.count == 8 && pricing.values[0] == "4.0")
    pricing.values[0] = "-1"
    pricing.update(remove:false)
    precondition(pricing.saved.isEmpty)
    pricing.values[0] = "12.75"
    pricing.update(remove:false)
    let overrides = try PriceBook.load()
    precondition(overrides["claude-opus-5-6"]?.first == 12.75)
    pricing.update(remove:true)
    let restored = try PriceBook.load()
    precondition(restored.isEmpty && pricing.values[0] == "4.0")
    let db = try Archive(write:true)
    // History captures its clock at initialization. Reading wall time again here can
    // put the fixture one second ahead of the live meter but inside the SQL query.
    let history = History()
    let time = history.now
    let future = History()
    future.tick(time - 1)
    future.record("boundary",1,"claude-opus-5-6","CC-boundary",time,Counts(fresh:2,cached:0,output:3))
    precondition(future.pending.count == 1 && future.snapshot().meter.apiCost.micro == nil)
    future.tick(time)
    precondition(future.snapshot().meter.apiCost.micro == 68)
    history.record("1",0,"shared","CX-one",time,Counts(fresh:20,cached:80,output:4))
    history.record("2",1,"shared","CC-two",time,Counts(fresh:25,cached:25,output:8))
    history.record("3",1,"claude-opus-5-6","CC-three",time,Counts(fresh:2,cached:0,output:3))
    history.record("4",4,"grok","GR-four",time,Counts(fresh:1,cached:0,output:1))
    try db.save(history.pending,changes:[:],samples:[])
    interval.t=time
    let traffic = try SampleUsage(interval,db:db)
    precondition(traffic.from==time-9 && traffic.until==time+1)
    precondition(traffic.tokens==169 && traffic.records==4 && traffic.byModel.count==4)
    let resource = Store()
    resource.span="Live"
    var view = history.snapshot()
    view.impact=Impact(load:interval,rows:[],notes:[])
    resource.data=view
    resource.selectResource(interval)
    precondition(resource.selectedImpact?.load.t==time)
    resource.span="Today"
    precondition(resource.selectedLoad==nil && resource.selectedImpact==nil)
    let root = Store()
    root.data = history.snapshot()
    let inspect=Store()
    var sample=history.snapshot()
    sample.agents[0].running=true
    sample.agents[0].jobs=(1...31).map { TerminalJob(id:"job-\($0)",pid:4100+$0,start:time,tools:["Codex"]) }
    sample.agents[0].children=[ChildActivity(id:"child-x",time:time,model:"model-x")]
    sample.agents[1].counts=Counts(fresh:1000)
    let table=LiveTable(store:inspect,d:sample)
    inspect.order=3
    inspect.agentView="recent"
    inspect.busyFirst=true
    precondition(table.visibleAgents.first?.id==sample.agents[0].id)
    inspect.busyFirst=false
    precondition(table.visibleAgents.first?.id==sample.agents[1].id)
    inspect.filter="4131"
    precondition(table.visibleAgents.map(\.id)==[sample.agents[0].id])
    inspect.filter="child-x"
    precondition(table.visibleAgents.count==1)
    print("PASS • 31 terminal jobs, child search and optional busy-first ranking")
    root.show(3)
    root.compare("Providers")
    let all = root.comparison!
    settle(all)
    precondition(all.period.overall.counts.total == 169 && all.period.families.count == 3)
    precondition(all.period.overall.cacheRate == 100.0 * 105 / 153)
    precondition(all.period.overall.cost.priced == 1)
    precondition(all.period.overall.cost.records == 4)
    precondition(all.period.overall.cost.micro == 68 && root.data?.meter.apiCost.micro == 68)
    precondition(Collector.terminalJobs(pid:Int32(getpid()),session:"test") == nil)
    root.openSource(1)
    let claude = root.inspector!
    settle(claude)
    precondition(claude.period.overall.counts.total == 63 && claude.period.models.count == 2)
    precondition(claude.period.sessions.count == 2 && claude.period.days.count == 1)
    precondition(claude.data!.meter.providerPreview(1).contains("63 tokens"))
    claude.modelFilter = "shared"
    claude.reload()
    settle(claude)
    precondition(claude.period.overall.counts.total == 58)
    let profile = claude.period.models.values.first!
    precondition(profile.distribution(0)?.volume.first == 50)
    precondition(profile.distribution(1)?.maximum == 8)
    precondition(profile.distribution(3) == nil)
    claude.inspect(time..<(time+1))
    settle(claude)
    precondition(claude.narrowed.overall.counts.total == 58)
    precondition(claude.narrowed.models.values.first?.distribution(2)?.volume.first == 33)
    claude.period.window = time..<(time+1)
    claude.inspect((time-60)..<(time+60))
    settle(claude)
    precondition(claude.timeFilter == time..<(time+1) && claude.narrowed.overall.counts.total == 58)
    root.openSource(4)
    settle(root.inspector!)
    precondition(root.inspector!.period.overall.counts.total == 2)
    root.inspector = nil
    precondition(root.tab == 3 && root.comparison === all && all.period.overall.counts.total == 169)
    root.show(1)
    precondition(root.comparison == nil && root.inspector == nil)
    print("PASS • Quotas totals, weighted cache hit, shared model names, Claude drill-down, selection, Grok and return navigation")
  }
}
