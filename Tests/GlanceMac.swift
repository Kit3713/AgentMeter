import AppKit
import Foundation

/// Synthetic reports only. This exercise never starts a collector, creates
/// a notification center, publishes to a widget suite or opens a window.
@MainActor enum GlanceMacTests {
  private final class LayoutFixture:GlanceLayoutPreferences {
    var values = [String:Any]()
    func object(forKey key:String) -> Any? { values[key] }
    func set(_ value:Any?,forKey key:String) { values[key] = value }
    func removeObject(forKey key:String) { values[key] = nil }
  }

  private static func layouts() throws {
    let prefs = LayoutFixture()
    let target = "id:" + String(repeating:"a",count:32)
    let displays = [PanelSpot.Display(id:"external",frame:NSRect(x:800,y:0,width:900,height:600),
                                     visible:NSRect(x:800,y:15,width:900,height:570))]
    let spot = PanelSpot(NSRect(x:880,y:180,width:320,height:400),on:displays)!
    let original = try JSONEncoder().encode(spot)
    prefs.values = ["glanceTarget":target,"glancePreset":"build","menuIcon":4,"panelLayout":2,
                    "widgetSlot0":4,"barSlot1":5,"dashboardSlot2":6,"hidePanelQuotaValues":true,
                    "shareAppleWidgets":true,"panelNames":true,"notifyTimers":true,
                    "dockMetric":3,"panelOpacity":84,"hideRing.CX":true,
                    "panelSpeeds":true,"desktopPanel":true,"arbitrary":"PRIVATE","desktopPanelSpot":original]
    precondition(GlanceLayout.metrics.count == Glance.labels.count+1 &&
                 Set(GlanceLayout.metrics).count == GlanceLayout.metrics.count)
    let first = try GlanceLayout.save("  Build  ",in:prefs)
    let content = String(decoding:prefs.values[GlanceLayout.key] as! Data,as:UTF8.self)
    precondition(content.contains("ai.cpu") && !content.contains("PRIVATE"))
    for key in ["shareAppleWidgets","panelNames","notifyTimers","panelSpeeds","desktopPanel","glancePresentation"] {
      precondition(!content.contains("\""+key+"\""))
      prefs.values[key] = false
    }
    precondition((try? GlanceLayout.save("buILD",in:prefs)) == nil)
    precondition((try? GlanceLayout.save("invalid\nlayout",in:prefs)) == nil)
    precondition((try? GlanceLayout.save(String(repeating:"x",count:33),in:prefs)) == nil)
    prefs.values["glanceTarget"] = "host-alias"
    precondition((try? GlanceLayout.save("Host",in:prefs)) == nil)
    prefs.values["glanceTarget"] = "@fleet"
    prefs.values["glancePreset"] = "fleet"
    prefs.values["panelLayout"] = 1
    prefs.values["widgetSlot0"] = 10
    prefs.values["desktopPanelSpot"] = nil
    let second = try GlanceLayout.save("Fleet",in:prefs)
    precondition(GlanceLayout.activeID(prefs) == second)
    precondition(GlanceLayout.all(prefs).first!.modified(in:prefs))
    precondition(GlanceLayout.apply(first,in:prefs))
    precondition(prefs.values["glanceTarget"] as? String == target && prefs.values["glancePreset"] as? String == "build")
    precondition(prefs.values["widgetSlot0"] as? Int == 4 && prefs.values["panelLayout"] as? Int == 2)
    let position = try JSONDecoder().decode(PanelSpot.self,from:prefs.values[PanelSpot.key] as! Data)
    precondition(position == spot && position.topLeft(.zero,on:[]) == nil)
    precondition(position.topLeft(.zero,on:displays) == NSPoint(x:880,y:580))
    precondition(!GlanceLayout.all(prefs).first!.modified(in:prefs))
    for key in ["shareAppleWidgets","panelNames","notifyTimers","panelSpeeds","desktopPanel","glancePresentation"] {
      precondition(prefs.values[key] as? Bool == false)
    }
    let updated = try GlanceLayout.save("Rebuild",in:prefs,replacing:first)
    precondition(updated == first && GlanceLayout.all(prefs).first?.name == "Rebuild")
    prefs.values["glancePresentation"] = true
    precondition(GlanceLayout.all(prefs).isEmpty && GlanceLayout.activeID(prefs) == nil)
    precondition(!GlanceLayout.apply(second,in:prefs) && GlanceLayout.concealed(prefs))
    precondition((try? GlanceLayout.save("While hidden",in:prefs)) == nil)
    prefs.values["glancePresentation"] = false
    precondition(GlanceLayout.apply(second,in:prefs) && prefs.values[PanelSpot.key] == nil)
    try GlanceLayout.delete(second,in:prefs)
    precondition(GlanceLayout.activeID(prefs) == nil && prefs.values["glanceTarget"] as? String == "@fleet")
    prefs.values["glanceTarget"] = "@local"
    for i in 2...8 { try GlanceLayout.save("Desk \(i)",in:prefs) }
    precondition(GlanceLayout.all(prefs).count == 8)
    precondition((try? GlanceLayout.save("Ninth",in:prefs)) == nil)
    prefs.values[GlanceLayout.key] = Data("malformed".utf8)
    precondition(!GlanceLayout.apply(first,in:prefs) && prefs.values["glanceTarget"] as? String == "@local")
  }

  static func run() {
    try! layouts()
    let t = 1_800_000_000
    let identifier = String(repeating:"e",count:32)
    let local = MacPin("@local",preset:"attention")
    let machine = MacPin("id:"+identifier,preset:"quota")
    let fleet = MacPin("@fleet",preset:"fleet")
    precondition(local.arguments == ["--preset","attention","--json"])
    precondition(fleet.arguments == ["--preset","fleet","--json","--fleet"])
    precondition(machine.arguments == ["--preset","quota","--json","--machine","id:"+identifier])
    precondition(MacPin("host",preset:"attention").arguments == nil)
    precondition(MacPin("id:invalid",preset:"quota").arguments == nil)
    precondition(MacPin("@local",preset:"--refresh").preset == "attention")
    let host:ObjectMap = ["local":false,"host":"builder","selectionKey":"stub","machineID":identifier,
                          "state":"fresh","platform":"Linux"]
    precondition(machine.matches(DashboardMachine(host)!))
    var reused = host
    reused["machineID"] = String(repeating:"1",count:32)
    precondition(!machine.matches(DashboardMachine(reused)!))

    func sample(_ pin:MacPin,_ changes:ObjectMap = [:]) -> ObjectMap {
      let rows:[ObjectMap] = [
        ["label":"Codex","provider":0,"leftPct":99.8,"minutes":10080,"reset":t+200],
        ["label":"Codex","provider":0,"leftPct":0.3,"minutes":300,"reset":t+220],
        ["label":"AG Claude/GPT","provider":3,"leftPct":0,"minutes":300,"reset":t+220],
        ["label":"Claude","provider":1,"leftPct":NSNull(),"minutes":10080,"reset":t+220],
        ["label":"Expired","provider":2,"leftPct":90,"minutes":300,"reset":t],
        ["label":"Other","provider":NSNull(),"leftPct":101,"minutes":10080,"reset":t+220]
      ]
      let report:ObjectMap = ["schema":1,"scope":pin.scope,"host":pin.installation == nil ? pin.target:"builder",
        "preset":pin.preset,"source":"cached","state":"fresh","observedAt":t,"validUntil":t+30,
        "waiting":0,"waitingComplete":true,"busy":4,"expired":2,"title":"Four busy","compact":"4 busy",
        "quotas":rows,"metrics":[["id":"agents.busy","label":"Busy","text":"4"]]]
      return report.merging(changes) { _,new in new }
    }
    for pin in [local,machine,fleet] {
      let report = MacGlance(sample(pin),pin:pin,now:t)!
      precondition(report.dock(1,now:t) == nil && report.dock(2,now:t) == "2")
      precondition(report.dock(3,now:t+29) == "4" && report.dock(3,now:t+30) == nil)
      precondition(report.metrics.count == 1 && report.quotas.count == 6)
      let marks = MenuQuota.marks(report.quotas,window:0)
      precondition(marks.map(\.left) == [0.3,0,-1,-1])
      precondition(marks.map(\.caption) == ["<1%","0%","—","—"])
      precondition(MenuQuota.marks(report.quotas,window:10080).first?.caption == ">99%")
      for state in ["unavailable","stale","denied"] {
        let invalid = MacGlance(sample(pin,["state":state]),pin:pin,now:t)!
        precondition(!invalid.current(at:t) && invalid.title.isEmpty && invalid.quotas.isEmpty &&
                     invalid.metrics.isEmpty && invalid.waiting == nil && invalid.expired == nil)
      }
      for bad in [["validUntil":t],["observedAt":t+20],["validUntil":NSNull()]] as [ObjectMap] {
        precondition(MacGlance(sample(pin,bad),pin:pin,now:t)?.current(at:t) == false)
      }
      let malformed = MacGlance(sample(pin,["waiting":true,"busy":1.5,"expired":-1]),pin:pin,now:t)!
      precondition(malformed.waiting == nil && malformed.busy == nil && malformed.expired == nil)
      let gap = MacGlance(sample(pin,["waiting":7,"waitingComplete":false]),pin:pin,now:t)!
      precondition(gap.dock(1,now:t) == nil)
      var gate = MacNoticeGate()
      let next = MacGlance(sample(pin,["waiting":1,"expired":120,"observedAt":t+1,"state":"partial"]),pin:pin,now:t+1)!
      precondition(next.dock(2,now:t+1) == "99+")
      precondition(gate.observe(report,now:t) == (false,false))
      precondition(gate.observe(next,now:t+1) == (true,!pin.fleet))
      precondition(gate.observe(next,now:t+2) == (false,false))
      precondition(gate.observe(gap,now:t+2) == (false,false))
      precondition(gate.observe(nil,now:t+3) == (false,false))
      precondition(gate.observe(next,now:t+4) == (false,false))
      precondition(gate.observe(report,now:t+30) == (false,false))

      // Coverage loss, temporarily hidden panels and out-of-order samples
      // must not allow two waiting notifications less than 15 minutes apart.
      func wait(_ count:Int,_ second:Int,_ sampled:Int? = nil) -> Bool {
        let now = t+second
        let reading = MacGlance(sample(pin,["waiting":count,"observedAt":t+(sampled ?? second),
                                           "validUntil":now+90]),pin:pin,now:now)!
        return gate.observe(reading,now:now).waiting
      }
      precondition(!wait(0,45))
      precondition(!wait(1,60))
      gate.pause()
      precondition(!wait(0,75))
      precondition(!wait(1,90))
      precondition(!wait(0,105,89))
      precondition(!wait(1,120))
      precondition(!wait(0,899))
      precondition(!wait(1,900))
      precondition(!wait(0,901))
      precondition(wait(1,902))
    }
    precondition(MacGlance(sample(machine),pin:local,now:t) == nil)
    let deadline:ObjectMap = ["id":"timers.next","label":"Next timer","text":"in 30s","unit":"unix","value":t+30]
    let before = MacGlance(sample(machine,["metrics":[deadline]]),pin:machine,now:t)!
    let gap = MacGlance(sample(machine,["expired":NSNull(),"validUntil":t+55]),pin:machine,now:t+31)!
    let confirmed = MacGlance(sample(machine,["expired":3,"validUntil":t+240]),pin:machine,now:t+42)!
    var alarm = MacNoticeGate()
    precondition(alarm.observe(before,now:t) == (false,false))
    precondition(alarm.observe(gap,now:t+31) == (false,false))
    precondition(alarm.observe(confirmed,now:t+42) == (false,true))
    precondition(alarm.observe(confirmed,now:t+44) == (false,false))
    precondition(alarm.observe(before,now:t) == (false,false))
    precondition(alarm.observe(confirmed,now:t+181) == (false,false))
    precondition(MacGlance(sample(machine,["host":"bad/path"]),pin:machine,now:t) == nil)
    precondition(MacGlance(sample(machine,["schema":true]),pin:machine,now:t) == nil)
    let kinds:[Any] = [0,1,2,3,4,NSNull(),3.5,7,true]
    precondition(QuotaPaint.providers(kinds,count:9) == [0,1,2,3,4,nil,nil,nil,nil])
    precondition(QuotaPaint.providers(kinds,count:1).isEmpty)
    precondition(QuotaPaint.fraction(0) == 0 && QuotaPaint.fraction(100) == 1)
    precondition(QuotaPaint.fraction(0.3) == 0.003 && QuotaPaint.fraction(.nan) == nil)
    precondition(QuotaPaint.stops(kind:0,style:0) == [0x407CF6,0x80BFFF,0xD5EEFF,0x91BAFF,0x6D78FB])
    precondition(QuotaPaint.stops(kind:2,style:0) == QuotaPaint.stops(kind:3,style:0))
    for dark in [false,true] {
      for kind in 0...4 {
        let icon = QuotaPaint.logo(kind:kind,left:31.75,size:20,style:0,dark:dark)!
        precondition(!icon.isTemplate && icon.size == NSSize(width:20,height:20))
        precondition(icon.representations.map(\.pixelsWide).sorted() == [20,40])
      }
    }
    precondition(QuotaPaint.logo(kind:0,left:.nan,size:20,style:0,dark:false) == nil)
    let mark = MenuQuota(kind:1,label:"Claude",left:0.25,window:"5h")
    precondition(MenuQuota.strip([mark],style:0,percent:false,rings:false)?.size.width == 24)
    precondition(MenuQuota.strip([mark],style:0,percent:true,rings:true)?.size.width == 76)
  }
}
