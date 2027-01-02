#if os(macOS) && AM_WIDGET_TESTS
import SwiftUI
import WidgetKit
import ImageIO
import UniformTypeIdentifiers
#if compiler(>=6.4.4) && canImport(ActivityKit) && !AM_WIDGET_NO_ACTIVITY
import ActivityKit
#endif

/// Runs as a plain, unentitled process. No app, widget, notification,
/// provider, Live Activity or control is registered by this executable.
@main
struct MeterWidgetTests {
    typealias Reading = MeterWidgetReading
    typealias Row = [String:Any]
    static let now = 1_800_000_000

    static func expect(_ condition: @autoclosure () -> Bool, line: Int = #line) {
        if !condition() { fatalError("Widget fixture failure on line \(line)") }
    }

    static func sample(_ scope: String = "machine", at clock: Int = now, preset: String = "attention") -> Row {
        let labels = ["Codex","Claude","AG Gemini","AG Claude/GPT"]
        let left: [Double] = [12.8,41.1,56.7,74.0]
        let notes = ["≈26m left","Likely lasts to reset","No recent use","Early ≈45m left"]
        let quotas: [Row] = labels.enumerated().map { index,label in
            ["provider":index,"minutes":index == 1 ? 10080 : 300,"leftPct":left[index],
             "forecast":notes[index],"forecastUntil":clock+83,
             "reset":clock + 3600 + 200*index,"label":scope == "fleet" ? "studio · "+label : label]
        }
        let metrics: [Row] = [
            ["id":"agents.waiting","text":"1","value":1],
            ["id":"agents.busy","text":"3","value":3],
            ["id":"ai.cpu","text":"21.8%","value":21.8],
            ["id":"ai.memory","text":"8.3 GB"],
            ["id":"ai.transfers","text":"18 MB/s"],
            ["id":"children.transfers","text":"6 kB/s"],
            ["id":"system.power","text":"32.4 W","label":"Estimated system power"],
            ["id":"ai.power","text":"6.2 W"]
        ]
        return ["schema":1,"host":scope == "local" ? "@local" : scope == "fleet" ? "@fleet" : "studio",
                "source":"cached","scope":scope,"preset":preset,"observedAt":clock-8,"ageSeconds":8,
                "validUntil":clock+83,"state":"fresh","waitingComplete":true,
                "metrics":metrics,"quotas":quotas,"title":"ignored","detail":"private-test-only","extra":"unused"]
    }

    static func project(_ row: Row, at clock: Int = now) -> Reading? {
        Reading.project(row,palette:0,showPercent:true,now:clock)
    }

    static func projection() throws {
        for scope in ["machine","fleet","local"] {
            for preset in ["attention","build","quota","local","fleet"] {
                let raw = sample(scope,preset:preset)
                let r = project(raw)!
                expect(r.scope.rawValue == scope && r.preset.rawValue == preset)
                expect(r.quotas.last?.provider == 3 && r.quotas.last?.label.hasSuffix("AG Claude/GPT") == true)
                expect(r.quotas.first?.forecast == "≈26m left" && r.quotas.last?.forecast == "Early ≈45m left")
                expect(r.metrics[4].label == "Windows process transfers" && r.metrics[5].label == "Windows child transfers")
                expect(r.metrics[6].label == "Est. system power" && r.metrics[7].label == "Est. AI power")
                expect(r.usable(at:now+82) && !r.usable(at:now+83) && !r.usable(at:now-1))
                expect(r.observedAt == now-8 && r.validUntil == now+83)
                let encoded = r.encoded()!
                expect(!String(decoding:encoded,as:UTF8.self).contains("private-test-only"))
                expect(Reading.decode(encoded,now:now) == r)
                expect(Reading.decode(encoded+Data([32]),now:now) == nil)
                expect(Reading.decode(encoded,now:now+83) == nil)
            }
        }
        let invalid: [(String,Any)] = [
            ("state","stale"),("state","denied"),("state","unavailable"),("schema",2),
            ("ageSeconds",-1),("ageSeconds",NSNull()),("observedAt",Int.max),("observedAt",true),
            ("source","unchecked"),("preset","unknown"),("validUntil",now),("scope","local"),
            ("host","id:"+String(repeating:"a",count:32)),("host",String(repeating:"a",count:32)),
            ("host","bad\nname"),("host","personal/path"),("host",""),("metrics",Array(repeating:Row(),count:9)),
            ("metrics",[["id":"private","text":"2"]]),("metrics",[["id":"ai.cpu","text":"secret message"]]),
            ("metrics",[["id":"agents.busy","text":"1"],["id":"agents.busy","text":"1"]]),
            ("quotas",[["provider":0,"label":"hidden-name","minutes":300,"leftPct":78,"reset":now+10]]),
            ("quotas",[["provider":0,"label":"Codex","minutes":300,"leftPct":true,"reset":now+10]]),
            ("quotas",[["provider":0,"label":"Codex","minutes":300,"leftPct":102,"reset":now+10]]),
            ("quotas",[["provider":0,"label":"Codex","minutes":300,"leftPct":45,"reset":now]]),
            ("quotas",[["provider":1,"label":"Codex","minutes":300,"leftPct":45,"reset":now+10]])
        ]
        for (name,value) in invalid {
            var invalid = sample()
            invalid[name] = value
            expect(project(invalid) == nil)
        }
        var row = sample("fleet")
        row["waitingComplete"] = false
        row["state"] = "partial"
        row["metrics"] = [["id":"agents.waiting","text":"0","value":0]]
        let partial = project(row)!
        expect(partial.partial && partial.metrics.first?.label == "Verified waits")
        row["quotas"] = []
        row["metrics"] = []
        expect(project(row) == nil)
        row["metrics"] = [["id":"timers.next","text":"in 30s","value":now+30]]
        expect(project(row)?.validUntil == now+30)
        row["metrics"] = [["id":"ai.writes","text":"<0.1 B/s"]]
        row["validUntil"] = nil
        expect(project(row)?.validUntil == now+15)
        row["observedAt"] = now-151
        expect(project(row) == nil)
        row = sample()
        var windows = Array(repeating:(row["quotas"] as! [Row])[0],count:32)
        windows[31]["reset"] = now+11
        row["quotas"] = windows
        let bounded = project(row)!
        expect(bounded.quotaCount == 32 && bounded.quotas.count == 4 && bounded.validUntil == now+11)
        windows.append(windows[0])
        row["quotas"] = windows
        expect(project(row) == nil)
        expect(Reading.project(sample(),palette:6,showPercent:true,now:now) == nil)
        var anonymous = sample()
        anonymous["quotas"] = [["provider":NSNull(),"label":"unused-secret",
                                "minutes":300,"leftPct":NSNull(),"reset":now+40] as Row]
        expect(project(anonymous)?.quotas.first?.label == "Quota")
        expect(project(anonymous)?.quotas.first?.leftPct == nil)
        expect(Reading.decode(Data(repeating:1,count:Reading.maximumBytes+1),now:now) == nil)
        var forecastRow = sample()
        var quota = (forecastRow["quotas"] as! [Row])[0]
        for text in ["Budget 2.8 pp/h","Budget <0.01 pp/h","Budget 1,265.27 pp/h","Early · Reset first",
                     "≈4d 5h left","Early ≈4h 30m left","Resets in 2h 10m","Limit reached"] {
            quota["forecast"] = text
            quota["forecastUntil"] = now+7
            forecastRow["quotas"] = [quota]
            let fresh = project(forecastRow)!
            expect(fresh.quotas[0].forecast == text && fresh.validUntil == now+7)
            expect(!fresh.usable(at:now+7))
        }
        for (text,until) in [("private name",now+7),("≈26m left",now),("≈26m left",now+86_400)] {
            quota["forecast"] = text
            quota["forecastUntil"] = until
            forecastRow["quotas"] = [quota]
            let current = project(forecastRow)!
            expect(current.quotas[0].forecast == nil && current.quotas[0].forecastUntil == nil)
            expect(current.validUntil == now+83)
        }
        print("PASS • 15 preset and source combinations, bounded fields, partial coverage, invalid and expired reports")
    }

    static func expiryAndPause() throws {
        let fm = FileManager.default
        let base = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString,isDirectory:true)
        try fm.createDirectory(at:base,withIntermediateDirectories:false)
        defer { try? fm.removeItem(at:base) }
        let snapshot = base.appendingPathComponent("WidgetSnapshot/glance")
        let store = MeterWidgetStore(syntheticRoot:base)
        let value = project(sample())!
        let instant = Date(timeIntervalSince1970:Double(now))
        expect(MeterEntry.entries(in:store,at:instant).first?.status == .waiting)
        expect(store.save(value,at:now))
        expect(store.hasEntry() && store.read(at:now) == value)
        let timeline = MeterEntry.entries(in:store,at:instant)
        expect(timeline.count == 2 && timeline[0].reading == value)
        expect(timeline[1].reading == nil && timeline[1].status == .expired)
        expect(timeline[1].date.timeIntervalSince1970 == Double(value.validUntil))
        expect(store.read(at:value.validUntil) == nil)
        expect(store.setPaused(true) && store.isPaused() && !store.hasEntry())
        expect(!store.save(value,at:now))
        expect(MeterEntry.entries(in:store,at:instant).first?.status == .paused)
        expect(store.setPaused(false) && !store.isPaused() && store.read(at:now) == nil)
        expect(store.save(value,at:now))
        expect(!store.save(value,at:now+83) && !store.hasEntry())
        let target = base.appendingPathComponent("fixture")
        try value.encoded()!.write(to:target)
        try fm.setAttributes([.posixPermissions:0o600],ofItemAtPath:target.path)
        try fm.createSymbolicLink(at:snapshot,withDestinationURL:target)
        expect(store.read(at:now) == nil && store.clear() && fm.fileExists(atPath:target.path))
        try fm.linkItem(at:target,to:snapshot)
        expect(store.read(at:now) == nil && store.clear())
        try Data(repeating:10,count:Reading.maximumBytes+2).write(to:snapshot)
        expect(store.read(at:now) == nil)
        expect(store.save(value,at:now))
        try fm.setAttributes([.posixPermissions:0o644],ofItemAtPath:snapshot.path)
        expect(store.read(at:now) == nil && store.clear())
        expect(!store.clear())
        print("PASS • timeline cutoff, pause and resume, file limits, redirected entries and removal")
    }

    static func cadence() {
        var checks = MeterWidgetCadence()
        let original = sample()
        let value = project(original)!
        expect(checks.action(for:value) == .reload)
        for offset in 1...82 {
            expect(checks.action(for:project(original,at:now+offset)!) == .skip)
        }
        expect(checks.action(for:project(sample(at:now+83),at:now+83)!) == .reload)
        var changed = sample(at:now+84)
        changed["validUntil"] = now+90
        expect(checks.action(for:project(changed,at:now+84)!) == .reload)
        expect(checks.action(for:project(sample("fleet",at:now+85),at:now+85)!) == .reload)
        expect(checks.action(for:project(sample("local",at:now+86),at:now+86)!) == .reload)
        var newer = sample("local",at:now+86)
        var newRows = newer["quotas"] as! [Row]
        newRows[0]["forecast"] = nil
        newer["quotas"] = newRows
        expect(checks.action(for:project(newer,at:now+87)!) == .reload)
        newRows[1]["reset"] = now+5_000
        newer["quotas"] = newRows
        expect(checks.action(for:project(newer,at:now+88)!) == .reload)
        print("PASS • unchanged polls skip writes, shortened cutoffs and target switches reload")
    }

    static func artwork() throws {
        expect(MeterWidgetArt.width(nil,in:100) == nil)
        expect(MeterWidgetArt.width(0,in:120) == 0 && MeterWidgetArt.width(100,in:120) == 120)
        expect(MeterWidgetArt.width(0.25,in:100) == 0.25)
        expect(MeterWidgetArt.stops(0,palette:0).count == 5)
        expect(MeterWidgetArt.stops(1,palette:0) == [0xC95F42,0xD97757,0xFFB688])
        expect(MeterWidgetArt.stops(3,palette:0) == [0x3186FF,0x00B95C,0xFBBC04,0xFC413D])
        for provider in 0...4 {
            for palette in 0...5 {
                let q = Reading.Quota(provider:provider,label:"Synthetic",leftPct:42,minutes:300,reset:now+90)
                for dark in [false,true] {
                    expect(MeterWidgetArt.picture(q,palette:palette,dark:dark)?.width == 96)
                }
            }
        }
        print("PASS • 60 native marks, fractional fill widths and split-provider gradients")
    }

    static func appearance() {
        let data = Reading.project(sample("fleet"),palette:4,showPercent:false,now:now)!
        let entry = MeterEntry(date:Date(timeIntervalSince1970:Double(now)),status:.ready,reading:data)
        expect(!MeterPercentage.app.visible(for:data) && MeterPercentage.app.visible(for:project(sample())!))
        expect(MeterInk.app.palette(for:data) == 4 && MeterInk.brand.palette(for:data) == 0)
        var combinations = 0
        for surface in MeterSurface.allCases {
            expect(surface.resolved(mode:.fullColor,showsBackground:true,increasedContrast:false) == surface)
            expect(surface.resolved(mode:.fullColor,showsBackground:false,increasedContrast:false) == .automatic)
            expect(surface.resolved(mode:.vibrant,showsBackground:true,increasedContrast:false) == .automatic)
            expect(surface.resolved(mode:.accented,showsBackground:true,increasedContrast:false) == .automatic)
            let contrast = surface.resolved(mode:.fullColor,showsBackground:true,increasedContrast:true)
            expect([.automatic,.dark,.light].contains(contrast) && contrast.scheme == surface.scheme)
            for ink in MeterInk.allCases {
                for option in MeterPercentage.allCases {
                    let style = MeterWidgetDisplay(percentages:option,ink:ink,surface:surface)
                    let result = entry.styled(style)
                    expect(result.reading == entry.reading && result.date == entry.date)
                    expect(result.display == style && result.display.percentages.visible(for:data) == (option == .show))
                    expect((0...5).contains(result.display.ink.palette(for:data)))
                    combinations += 1
                }
            }
        }
        expect(combinations == 147)
        expect(data.quotas[0].spokenLabel.contains("five-hour allowance"))
        expect(data.quotas[1].spokenLabel.contains("seven-day allowance"))
        expect(data.quotas[3].spokenLabel.contains("Antigravity Claude and GPT"))
        expect(data.quotas[3].spokenValue.contains("Early about 45 minutes left"))
        expect(data.quotas[0].spokenValue.contains("Resets "))
        expect(data.metrics[4].spokenValue == "18 megabytes per second")
        expect(data.metrics[6].spokenLabel == "Estimated system power" && data.metrics[6].spokenValue == "32.4 watts")
        let one = Reading.Metric(id:"ai.writes",text:"1 B/s",deadline:nil,estimated:false,verifiedOnly:false)
        expect(one.spokenValue == "1 byte per second")
        let tokens = Reading.Metric(id:"local.tokens",text:"8.20M",deadline:nil,estimated:false,verifiedOnly:false)
        expect(tokens.spokenValue == "8.20 million")
        let low = Reading.Quota(provider:1,label:"Claude",leftPct:0.02,minutes:300,reset:now+90)
        expect(low.spokenValue.contains("Low allowance") && low.spokenValue.contains("percent remaining"))
        let unknown = Reading.Quota(provider:nil,label:"Quota",leftPct:nil,minutes:300,reset:now+90)
        expect(unknown.spokenValue.contains("Remaining allowance unknown") && !unknown.spokenValue.contains("percent"))
        print("PASS • 147 appearance combinations, system tint, increased contrast and spoken labels")
    }

    @MainActor
    static func previews(_ output: URL) throws {
        let clock = Int(Date.now.timeIntervalSince1970)
        for (name,family,width,height,scope,preset) in [
            ("small",WidgetFamily.systemSmall,158,158,"local","quota"),
            ("medium",.systemMedium,338,158,"machine","build"),
            ("large",.systemLarge,338,354,"fleet","quota")
        ] {
            let data = project(sample(scope,at:clock,preset:preset),at:clock)!
            for style in [MeterWidgetDisplay(surface:.light),MeterWidgetDisplay(surface:.dark),
                          MeterWidgetDisplay(percentages:.hide,ink:.brand,surface:.ocean),
                          MeterWidgetDisplay(percentages:.show,ink:.sky,surface:.mint),
                          MeterWidgetDisplay(ink:.mint,surface:.plum),MeterWidgetDisplay(ink:.contrast,surface:.peach)] {
                let view = MeterReadout(reading:data,family:family,display:style).padding(15)
                    .frame(width:CGFloat(width),height:CGFloat(height))
                    .background { style.surface.backdrop.clipShape(RoundedRectangle(cornerRadius:21)) }
                    .environment(\.colorScheme,style.surface.scheme ?? .light)
                let renderer = ImageRenderer(content:view)
                renderer.scale = 2
                let url = output.appendingPathComponent(name + "-" + style.surface.rawValue + ".png")
                guard let image = renderer.cgImage,
                      let writer = CGImageDestinationCreateWithURL(url as CFURL,UTType.png.identifier as CFString,1,nil)
                else { fatalError("Preview unavailable") }
                CGImageDestinationAddImage(writer,image,nil)
                expect(CGImageDestinationFinalize(writer))
            }
        }
    }

    @MainActor static func main() async throws {
        try projection()
        try expiryAndPause()
        cadence()
        try artwork()
        appearance()
        let group = "AB12CD34EF" + MeterWidgetStore.suffix
        expect(MeterWidgetStore.group([group]) == group)
        expect(MeterWidgetStore.group([group,group]) == nil)
        expect(MeterWidgetStore.group(["wrong"+MeterWidgetStore.suffix]) == nil)
        expect(!AppleWidgetBridge.available && !AppleWidgetBridge.activitySupported && !AppleWidgetBridge.activityRunning)
        AppleWidgetBridge.publish(sample(),palette:0,showPercent:true)
        AppleWidgetBridge.clear()
        do {
            try await AppleWidgetBridge.startActivity(minutes:15)
            fatalError("An unentitled app must not start activities")
        } catch AppleWidgetBridge.StartError.unavailable {}
        await AppleWidgetBridge.endActivity()
        #if compiler(>=6.4.4) && canImport(ActivityKit) && !AM_WIDGET_NO_ACTIVITY
        if #available(macOS 27.3, *) {
            let state = MeterActivityAttributes.ContentState(reading:project(sample("fleet")))
            let bytes = try JSONEncoder().encode(state)
            expect(bytes.count < 4096)
        }
        #endif
        print("PASS • unprovisioned app is inert and the activity payload fits its budget")
        if CommandLine.arguments.count == 2 {
            try previews(URL(fileURLWithPath:CommandLine.arguments[1],isDirectory:true))
        }
    }
}
#endif
