import SwiftUI
import WidgetKit

/// Present the same cached values in words. The forecast stays anchored to
/// the saved reading and each timer uses its real target date.
private enum MeterSpeech {
    static func date(_ seconds: Int) -> String {
        Date(timeIntervalSince1970:Double(seconds)).formatted(date:.abbreviated,time:.shortened)
    }

    static func spoken(_ forecast: String) -> String {
        let units: [Character:String] = ["d":"day","h":"hour","m":"minute","s":"second"]
        return forecast.replacingOccurrences(of:"≈",with:"about ")
            .replacingOccurrences(of:"<",with:"less than ")
            .replacingOccurrences(of:"pp/h",with:"percentage points per hour")
            .split(separator:" ").map { word in
                guard let suffix = word.last, let unit = units[suffix], let count = Int(word.dropLast())
                else { return String(word) }
                return "\(count) " + unit + (count == 1 ? "" : "s")
            }.joined(separator:" ")
    }
}

extension MeterWidgetReading.Quota {
    var spokenLabel: String {
        let name = label.replacingOccurrences(of:"AG Claude/GPT",with:"Antigravity Claude and GPT")
            .replacingOccurrences(of:"AG Gemini",with:"Antigravity Gemini")
        return name + (minutes == 300 ? ", five-hour allowance" : ", seven-day allowance")
    }

    var spokenValue: String {
        var details: [String] = []
        if let left = leftPct {
            details.append(left.formatted(.number.precision(.fractionLength(0...4))) + " percent remaining")
            if left <= 10 { details.append("Low allowance") }
        } else {
            details.append("Remaining allowance unknown")
        }
        if let forecast { details.append(MeterSpeech.spoken(forecast)) }
        details.append("Resets " + MeterSpeech.date(reset))
        return details.joined(separator:". ")
    }
}

extension MeterWidgetReading.Metric {
    var spokenLabel: String {
        switch id {
        case "ai.power": return "Estimated AI power"
        case "local.power": return "Estimated local AI power"
        case "system.power": return estimated ? "Estimated system power" : "System power"
        case "timers.expired": return "Expired timers"
        case "agents.waiting": return verifiedOnly ? "Verified waits only" : "Waiting for input"
        default: return label
        }
    }

    var spokenValue: String {
        if let deadline { return MeterSpeech.date(deadline) }
        let value = text.replacingOccurrences(of:"<",with:"less than ")
        if id == "local.tokens" {
            let scales: [Character:String] = ["K":" thousand","M":" million","B":" billion"]
            if let last = value.last, let scale = scales[last] { return value.dropLast() + scale }
        }
        let units = [(" TB"," terabytes"),(" GB"," gigabytes"),(" MB"," megabytes"),(" kB"," kilobytes"),
                     (" B"," bytes"),(" W"," watts"),("%"," percent")]
        for (suffix,word) in units where value.hasSuffix(suffix) || value.hasSuffix(suffix+"/s") {
            let singular = value.hasPrefix("1 ") && word.hasSuffix("s")
            let unit = singular ? String(word.dropLast()) : word
            return value.replacingOccurrences(of:suffix,with:unit).replacingOccurrences(of:"/s",with:" per second")
        }
        return value
    }
}

private struct MeterCaption: ViewModifier {
    @Environment(\.colorSchemeContrast) private var contrast
    func body(content: Content) -> some View {
        content.foregroundStyle(.primary.opacity(contrast == .increased ? 1 : 0.78))
    }
}

enum MeterWidgetArt {
    static func color(_ rgb:UInt32) -> Color {
        Color(.sRGB,red:Double(rgb >> 16)/255,green:Double((rgb >> 8) & 255)/255,
              blue:Double(rgb & 255)/255)
    }

    static func stops(_ provider: Int?, palette: Int) -> [UInt32] {
        switch palette {
        case 2: return [0x069975,0x3BD9AF,0x93F7D2]
        case 3: return [0x2871D2,0x4AB4FC,0x9EDCFF]
        case 4: return [0xD77919,0xFBB642,0xFFE68A]
        case 5: return [0xFFFFFF,0xFFFFFF]
        default: break
        }
        switch provider {
        case 0: return [0x407CF6,0x80BFFF,0xD5EEFF,0x91BAFF,0x6D78FB]
        case 1: return [0xC95F42,0xD97757,0xFFB688]
        case 2,3: return [0x3186FF,0x00B95C,0xFBBC04,0xFC413D]
        case 4: return [0x8796AE,0xCBD4E8,0xF1F4FA]
        default: return [0x0D9D91,0x5CD7C7]
        }
    }

    static func width(_ left: Double?, in width: CGFloat) -> CGFloat? {
        guard let left,(0...100).contains(left),width.isFinite,width >= 0 else { return nil }
        return width * CGFloat(left/100)
    }

    static func picture(_ quota: MeterWidgetReading.Quota, palette: Int, dark: Bool) -> CGImage? {
        guard let kind = quota.provider else { return nil }
        let pixels = 96
        var data = Data(count:pixels*pixels*4)
        let ok = data.withUnsafeMutableBytes { buffer in
            am_quota_mark(buffer.bindMemory(to:UInt8.self).baseAddress,Int32(pixels),
                          Int32(kind),quota.leftPct ?? -1,Int32(palette),dark ? 1 : 0)
        }
        guard ok == 1, let provider = CGDataProvider(data:data as CFData),
              let space = CGColorSpace(name:CGColorSpace.sRGB) else { return nil }
        return CGImage(width:pixels,height:pixels,bitsPerComponent:8,bitsPerPixel:32,
                       bytesPerRow:pixels*4,space:space,bitmapInfo:CGBitmapInfo(rawValue:CGImageAlphaInfo.last.rawValue),
                       provider:provider,decode:nil,shouldInterpolate:true,intent:.defaultIntent)
    }
}

private struct MeterLogo: View {
    let quota: MeterWidgetReading.Quota
    let palette: Int
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    var body: some View {
        Group {
            if let image = MeterWidgetArt.picture(quota,palette:contrast == .increased ? 5 : palette,dark:scheme == .dark) {
                Image(decorative:image,scale:2).resizable().interpolation(.high)
            } else {
                Image(systemName:"questionmark.circle").resizable().scaledToFit().foregroundStyle(.secondary)
            }
        }.accessibilityHidden(true)
    }
}

private struct MeterFill: View {
    let quota: MeterWidgetReading.Quota
    let palette: Int
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.widgetRenderingMode) private var rendering
    private var colors: [Color] {
        if palette == 5 || contrast == .increased || rendering != .fullColor { return [.primary,.primary] }
        return MeterWidgetArt.stops(quota.provider,palette:palette).map(MeterWidgetArt.color)
    }
    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment:.leading) {
                Capsule().fill(.primary.opacity(0.13))
                if let width = MeterWidgetArt.width(quota.leftPct,in:proxy.size.width), width > 0 {
                    Capsule().fill(LinearGradient(colors:colors,startPoint:.leading,endPoint:.trailing))
                        .frame(width:width)
                        .widgetAccentable()
                }
            }
        }.frame(height:6).accessibilityHidden(true)
    }
}

private struct MeterQuotaLine: View {
    let quota: MeterWidgetReading.Quota
    let reading: MeterWidgetReading
    var compact = false
    var display = MeterWidgetDisplay()
    private var showPercent: Bool { display.percentages.visible(for:reading) }
    private var palette: Int { display.ink.palette(for:reading) }

    private var percent: String {
        guard let left = quota.leftPct else { return "Unknown" }
        if left > 0 && left < 1 { return "<1%" }
        if left > 99 && left < 100 { return ">99%" }
        return left.formatted(.number.precision(.fractionLength(0))) + "%"
    }

    private var label: some View {
        HStack(spacing:5) {
            Text(verbatim:quota.label).font(.subheadline.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.75)
            if compact { Spacer(minLength:0) }
            Text(verbatim:quota.window).font(.caption.weight(.medium)).modifier(MeterCaption()).fixedSize()
            if !compact { Spacer(minLength:0) }
            if !compact, let forecast = quota.forecast {
                Text(verbatim:forecast).font(.caption.weight(.medium)).modifier(MeterCaption())
                    .lineLimit(1).minimumScaleFactor(0.78)
            }
            if let left = quota.leftPct, left <= 10 {
                Image(systemName:"exclamationmark.triangle.fill").font(.caption)
                    .accessibilityLabel("Low allowance")
            }
            if !compact && (showPercent || quota.leftPct == nil) {
                Text(verbatim:percent).font(.body.weight(.semibold)).monospacedDigit().fixedSize()
            }
        }
    }

    var body: some View {
        Group {
            if compact {
                VStack(alignment:.leading,spacing:5) {
                    HStack(spacing:8) {
                        MeterLogo(quota:quota,palette:palette).frame(width:31,height:31)
                        VStack(alignment:.leading,spacing:0) {
                            if showPercent || quota.leftPct == nil {
                                HStack(spacing:4) {
                                    Text(verbatim:percent).font(.title2.bold()).monospacedDigit()
                                        .lineLimit(1).minimumScaleFactor(0.75)
                                    if quota.leftPct != nil && quota.forecast == nil {
                                        Text("left").font(.caption).modifier(MeterCaption())
                                    }
                                }
                            }
                            if let forecast = quota.forecast {
                                Text(verbatim:forecast).font(.caption.weight(.medium))
                                    .lineLimit(showPercent ? 1 : 2).minimumScaleFactor(0.75)
                            } else if !showPercent && quota.leftPct != nil {
                                Text("Remaining").font(.subheadline.weight(.medium)).modifier(MeterCaption())
                                    .lineLimit(1).minimumScaleFactor(0.75)
                            }
                        }
                    }
                    label
                    MeterFill(quota:quota,palette:palette)
                }
            } else {
                HStack(spacing:9) {
                    MeterLogo(quota:quota,palette:palette).frame(width:29,height:29)
                    VStack(spacing:5) {
                        label
                        MeterFill(quota:quota,palette:palette)
                    }
                }
            }
        }
        .accessibilityElement(children:.ignore)
        .accessibilityLabel(Text(verbatim:quota.spokenLabel))
        .accessibilityValue(Text(verbatim:quota.spokenValue))
    }
}

struct MeterCountdown: View {
    let endsAt: Int
    var body: some View {
        let end = Date(timeIntervalSince1970:Double(endsAt))
        Text(timerInterval:min(Date.now,end)...end,countsDown:true)
            .monospacedDigit().lineLimit(1).minimumScaleFactor(0.75)
            .frame(maxWidth:68,alignment:.trailing)
    }
}

private struct MeterMetricTile: View {
    let field: MeterWidgetReading.Metric
    var large = false
    var body: some View {
        VStack(alignment:.leading,spacing:1) {
            HStack(spacing:4) {
                if field.alert {
                    Image(systemName:"exclamationmark.circle.fill").foregroundStyle(.orange)
                }
                Text(verbatim:field.label)
            }
            .font(.caption.weight(.medium)).modifier(MeterCaption())
            .lineLimit(1).minimumScaleFactor(0.73)
            Group {
                if let deadline = field.deadline { MeterCountdown(endsAt:deadline) }
                else { Text(verbatim:field.text) }
            }
            .font(large ? .title.bold() : .title3.weight(.semibold))
            .monospacedDigit().lineLimit(1).minimumScaleFactor(0.65)
        }
        .frame(maxWidth:.infinity,alignment:.leading)
        .accessibilityElement(children:.ignore)
        .accessibilityLabel(Text(verbatim:field.spokenLabel))
        .accessibilityValue(Text(verbatim:field.spokenValue))
    }
}

extension MeterWidgetReading {
    var focus: [Metric] {
        let eligible = metrics.filter { $0.id != "quota.left" && $0.id != "quota.reset" }
        if preset == .attention { return eligible.filter(\.alert) + eligible.filter { !$0.alert } }
        return eligible
    }
}

private struct MeterSource: View {
    let reading: MeterWidgetReading
    var body: some View {
        HStack(spacing:4) {
            if reading.partial {
                Image(systemName:"circle.lefthalf.filled").accessibilityLabel("Partial coverage")
            }
            Text(reading.partial ? "Cached · Partial" : "Cached")
            Text(Date(timeIntervalSince1970:Double(reading.observedAt)),style:.relative)
            Text("old")
        }.font(.caption2).modifier(MeterCaption()).lineLimit(1).minimumScaleFactor(0.8)
          .accessibilityElement(children:.ignore)
          .accessibilityLabel(reading.partial ? "Cached reading age, partial coverage" : "Cached reading age")
          .accessibilityValue(Text(Date(timeIntervalSince1970:Double(reading.observedAt)),style:.relative))
    }
}

struct MeterReadout: View {
    let reading: MeterWidgetReading
    let family: WidgetFamily
    var display = MeterWidgetDisplay()
    private var small: Bool { family == .systemSmall }
    private var large: Bool { family == .systemLarge }
    private var quotaFirst: Bool { reading.preset == .quota || reading.focus.isEmpty }
    private var symbol: String {
        switch reading.scope {
        case .local: return "desktopcomputer"
        case .machine: return "server.rack"
        case .fleet: return "network"
        }
    }

    private func metrics(_ count: Int) -> some View {
        let rows = Array(reading.focus.prefix(count))
        let columns = Array(repeating:GridItem(.flexible(),spacing:10,alignment:.leading),count:small ? 1 : 2)
        return LazyVGrid(columns:columns,alignment:.leading,spacing:9) {
            ForEach(rows,id:\.id) { field in
                MeterMetricTile(field:field,large:small && rows.count == 1)
            }
        }
    }

    var body: some View {
        let quotaLimit = small ? 1 : (large ? (quotaFirst ? 4 : 2) : (quotaFirst ? 2 : 1))
        let shown = min(quotaLimit,reading.quotas.count)
        let hasQuota = shown > 0 && (!small || quotaFirst)
        VStack(alignment:.leading,spacing:large ? 11 : 5) {
            HStack(spacing:5) {
                Image(systemName:symbol).imageScale(.small).foregroundStyle(.secondary).accessibilityHidden(true)
                Text(verbatim:reading.displayHost).font(.subheadline.weight(.semibold))
                    .lineLimit(1).truncationMode(.middle).minimumScaleFactor(0.76)
                Spacer(minLength:0)
                if hasQuota && !small {
                    Text("Remaining").font(.caption).modifier(MeterCaption())
                    if reading.quotaCount > shown {
                        Text("+\(reading.quotaCount-shown) more").font(.caption.bold()).modifier(MeterCaption())
                    }
                }
            }.accessibilityElement(children:.combine).accessibilityAddTraits(.isHeader)
            Spacer(minLength:0)
            if reading.preset == .quota && !hasQuota {
                Text("No current quota").font(.subheadline.weight(.medium)).modifier(MeterCaption())
            }
            if !quotaFirst || !hasQuota {
                metrics(small ? (quotaFirst ? 1 : 2) : (large ? (hasQuota ? 6 : 8) : (hasQuota || quotaFirst ? 2 : 4)))
            }
            if hasQuota {
                ForEach(0..<shown,id:\.self) { index in
                    MeterQuotaLine(quota:reading.quotas[index],reading:reading,compact:small,display:display)
                }
                if large && quotaFirst && !reading.focus.isEmpty { metrics(2) }
            }
            Spacer(minLength:0)
            HStack(spacing:6) {
                MeterSource(reading:reading)
                Spacer(minLength:0)
                if !small, hasQuota, let first = reading.quotas.first {
                    Text("Top row resets").font(.caption2).modifier(MeterCaption())
                    MeterCountdown(endsAt:first.reset).font(.caption.weight(.medium))
                }
            }
        }
    }
}

struct MeterEntryView: View {
    let entry: MeterEntry
    @Environment(\.widgetFamily) private var family
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.showsWidgetContainerBackground) private var showsBackground
    @Environment(\.widgetRenderingMode) private var mode
    var body: some View {
        let surface = entry.display.surface.resolved(mode:mode,showsBackground:showsBackground,
                                                     increasedContrast:contrast == .increased)
        content.environment(\.colorScheme,surface.scheme ?? scheme)
            .containerBackground(for:.widget) { surface.backdrop }
    }

    @ViewBuilder private var content: some View {
        if let value = entry.reading, value.usable(at:Int(max(entry.date,.now).timeIntervalSince1970)) {
            MeterReadout(reading:value,family:family,display:entry.display)
        } else {
            VStack(alignment:.leading,spacing:7) {
                Image(systemName:entry.status == .paused ? "eye.slash" : "waveform.path.ecg")
                    .font(.title2).foregroundStyle(.secondary)
                Text("AgentMeter").font(.headline)
                Text(entry.status == .paused ? "Paused in Control Center" :
                     entry.status == .expired || entry.status == .ready ? "Waiting for fresh readings" :
                        "Share a pinned reading in AgentMeter")
                    .font(.caption).modifier(MeterCaption()).lineLimit(3)
            }
            .frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.leading)
        }
    }
}

struct MeterLiveView: View {
    let reading: MeterWidgetReading?
    let endsAt: Int
    var heading = true
    var body: some View {
        VStack(alignment:.leading,spacing:7) {
            if heading {
                HStack {
                    Text(reading?.displayHost ?? "AgentMeter").font(.headline).lineLimit(1)
                    Spacer()
                    MeterCountdown(endsAt:endsAt).font(.subheadline)
                }
            }
            if let reading {
                if (reading.preset == .quota || reading.focus.isEmpty), let first = reading.quotas.first {
                    MeterQuotaLine(quota:first,reading:reading)
                } else {
                    HStack(spacing:10) {
                        ForEach(Array(reading.focus.prefix(2)),id:\.id) { metric in
                            MeterMetricTile(field:metric)
                        }
                    }
                }
                MeterSource(reading:reading)
            } else {
                Text("No current reading").modifier(MeterCaption())
            }
        }
    }
}
