import AppKit
import SwiftUI
import AgentMeterCore

let badges = sources.map {
  [["codex"], ["claude"], ["antigravity", "gemini"], ["antigravity", "claude"], ["grok"], [], []][
    $0.kind]
}
private let images: [String: NSImage] = {
  var all = [String: NSImage]()
  // Managed reports can contain products absent from the local profile.
  for name in ["codex","claude","gemini","antigravity","grok"] {
    if let url = Bundle.main.url(forResource: name, withExtension: "svg"),
      let image = NSImage(contentsOf: url)
    {
      all[name] = image
    }
  }
  return all
}()
struct Brand: View {
  let index: Int
  var compact = false
  @Environment(\.colorScheme) private var scheme
  static func artwork(_ product:String) -> NSImage? {
    switch product {
    case "codex-desktop": return images["codex"]
    case "claude-desktop": return images["claude"]
    default: return images[product]
    }
  }
  private var marks: [String] {
    compact ? Array(badges[index].prefix(1)) : badges[index]
  }
  var body: some View {
    if [2,3].contains(sources[index].kind),
       let mark = QuotaPaint.logo(kind:sources[index].kind,left:100,size:17,style:0,dark:scheme == .dark) {
      Image(nsImage:mark).resizable().frame(width:17,height:17).accessibilityHidden(true)
    } else {
      ordinary
    }
  }
  private var ordinary:some View {
    HStack(spacing: 2) {
      if marks.isEmpty || !marks.contains(where: { images[$0] != nil }) {
        Image(systemName:sources[index].kind == 6 ? "cpu" : marks.isEmpty ? "cloud" : "terminal")
          .foregroundStyle(palette[index]).frame(width:17,height:17).accessibilityHidden(true)
      }
      ForEach(marks, id: \.self) { n in
        if let img = images[n] {
          Image(nsImage: img).resizable().scaledToFit().frame(width: 17, height: 17)
            .accessibilityHidden(true)
        }
      }
    }.overlay(alignment:.bottomTrailing) {
      if compact, badges[index].count > 1, let name = badges[index].last, let img = images[name] {
        Image(nsImage:img).resizable().scaledToFit().frame(width:10,height:10)
          .background(ink,in:Circle()).offset(x:2,y:2).accessibilityHidden(true)
      }
    }
  }
}

/// The same remaining percentage drives the renderer, labels and filled bars.
/// A missing reading must not look like a depleted plan.
enum QuotaPaint {
  static let palettes = ["Color to black & white","Color to gray","Mint","Sky","Amber","High contrast"]
  static func style(_ value:Int) -> Int { palettes.indices.contains(value) ? value : 0 }
  static func stops(kind:Int,style:Int) -> [Int] {
    switch style {
    case 2: return [0x069975,0x3BD9AF,0x93F7D2]
    case 3: return [0x2871D2,0x4AB4FC,0x9EDCFF]
    case 4: return [0xD77919,0xFBB642,0xFFE68A]
    case 5: return [0xFFFFFF,0xFFFFFF]
    default: break
    }
    switch kind {
    case 0: return [0x407CF6,0x80BFFF,0xD5EEFF,0x91BAFF,0x6D78FB]
    case 1: return [0xC95F42,0xD97757,0xFFB688]
    case 2,3: return [0x3186FF,0x00B95C,0xFBBC04,0xFC413D]
    case 4: return [0x8796AE,0xCBD4E8,0xF1F4FA]
    default: return [0x0D9D91,0x5CD7C7]
    }
  }
  static func fraction(_ left:Double?) -> Double? {
    guard let left,(0...100).contains(left) else { return nil }
    return left/100
  }
  static func providers(_ raw:Any?,count:Int) -> [Int?] {
    guard let fields = raw as? [Any],fields.count == count else { return [] }
    return fields.map { value in
      guard let number = QuotaPolicy.number(value),let kind = Int(exactly:number.doubleValue),
            (0...4).contains(kind) else { return nil }
      return kind
    }
  }
  static func colors(kind:Int,style:Int,contrast:ColorSchemeContrast) -> [Color] {
    if contrast == .increased || style == 5 { return [.primary,.primary] }
    return stops(kind:kind,style:style).map { rgb in
      Color(.sRGB,red:Double(rgb >> 16)/255,green:Double((rgb >> 8) & 255)/255,blue:Double(rgb & 255)/255)
    }
  }
  static func precise(_ left:Double) -> String {
    if left == -2 { return "Stale reading" }
    guard fraction(left) != nil else { return "No current reading" }
    if left > 0 && left < 0.0001 { return "<0.0001% left" }
    if left < 100 && left > 99.9999 { return ">99.9999% left" }
    return left.formatted(.number.precision(.fractionLength(0...4))) + "% left"
  }
  // The status item's appearance can differ from both the dashboard and
  // system preferences. Keep the two backing resolutions and backgrounds apart.
  private static let artwork:NSCache<NSString,NSImage> = {
    let cache = NSCache<NSString,NSImage>()
    cache.countLimit = 96
    cache.totalCostLimit = 4*1024*1024
    return cache
  }()
  static func logo(kind:Int,left:Double,size:Int,style:Int,dark:Bool) -> NSImage? {
    guard (0...4).contains(kind),(12...128).contains(size),
          fraction(left) != nil || left == -1 || left == -2 else { return nil }
    let index = self.style(style)
    let key = "\(kind)/\(left.bitPattern)/\(size)/\(index)/\(dark)" as NSString
    if let image = artwork.object(forKey:key) { return image }
    let points = NSSize(width:size,height:size)
    let image = NSImage(size:points)
    for scale in [1,2] {
      let pixels = size*scale
      var data = Data(count:pixels*pixels*4)
      let ok = data.withUnsafeMutableBytes { buffer in
        am_quota_mark(buffer.bindMemory(to:UInt8.self).baseAddress,Int32(pixels),
                      Int32(kind),left,Int32(index),dark ? 1:0)
      }
      guard ok == 1, let provider = CGDataProvider(data:data as CFData),
            let cg = CGImage(width:pixels,height:pixels,bitsPerComponent:8,bitsPerPixel:32,bytesPerRow:pixels*4,
              space:CGColorSpace(name:CGColorSpace.sRGB)!,bitmapInfo:CGBitmapInfo(rawValue:CGImageAlphaInfo.last.rawValue),
              provider:provider,decode:nil,shouldInterpolate:true,intent:.defaultIntent) else { return nil }
      let rep = NSBitmapImageRep(cgImage:cg)
      rep.size = points
      image.addRepresentation(rep)
    }
    image.isTemplate = false
    artwork.setObject(image,forKey:key,cost:size*size*20)
    return image
  }
}

struct QuotaLogo:View {
  let kind:Int,left:Double,size:Int
  @Environment(\.colorScheme) private var scheme
  @AppStorage("quotaPalette") private var style = 0
  var body:some View {
    Group {
      if let mark = QuotaPaint.logo(kind:kind,left:left,size:size,style:style,dark:scheme == .dark) {
        Image(nsImage:mark).resizable().interpolation(.high)
      } else {
        Image(systemName:"questionmark.circle").resizable().scaledToFit().foregroundStyle(.secondary)
      }
    }.frame(width:CGFloat(size),height:CGFloat(size)).accessibilityHidden(true)
  }
}

struct QuotaBar:View {
  let kind:Int,left:Double
  @Environment(\.colorScheme) private var scheme
  @Environment(\.colorSchemeContrast) private var contrast
  @AppStorage("quotaPalette") private var style = 0
  private var colorStops:[Color] {
    QuotaPaint.colors(kind:kind,style:style,contrast:contrast)
  }
  var body:some View {
    GeometryReader { box in
      ZStack(alignment:.leading) {
        Capsule().fill(Color.primary.opacity(scheme == .dark ? 0.14:0.11))
        if let fraction = QuotaPaint.fraction(left),fraction > 0 {
          // Stretch all stops over the *filled* width, with no minimum
          // visual balance. Empty windows show only the background track.
          Capsule().fill(LinearGradient(colors:colorStops,startPoint:.leading,endPoint:.trailing))
            .frame(width:box.size.width*CGFloat(fraction))
        }
      }
    }.frame(height:6).help(QuotaPaint.precise(left)).accessibilityHidden(true)
  }
}

// An explicit menu action only. Leave existing status lines and symlinks alone.
func connectClaude(_ index:Int=1) -> String {
  guard sources.indices.contains(index),sources[index].kind==1,let root=sources[index].configRoot else { return "Choose a Claude projects directory." }
  let file = root.appendingPathComponent("settings.json")
  let bin = home.appendingPathComponent(".local/bin/agentmeter")
  let command = "\"$HOME/.local/bin/agentmeter\" statusline" + (index==1 ? "" : " --account "+keys[index])
  do {
    guard fm.isExecutableFile(atPath: bin.path),
      bin.resolvingSymlinksInPath().path
        == Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/agentmeter").path
    else { return "Check the agentmeter link in ~/.local/bin first." }
    if !fm.fileExists(atPath:file.path) {
      guard fm.isReadableFile(atPath:file.deletingLastPathComponent().path) else {
        return "Run Claude Code once to create its home folder, then reconnect."
      }
      let fresh = ["statusLine":["type":"command","command":command]]
      let data = try JSONSerialization.data(withJSONObject:fresh,options:[.prettyPrinted,.withoutEscapingSlashes])
      try data.write(to:file,options:.withoutOverwriting)
      return "Created personal settings. Waiting for Claude Code to send quota data."
    }
    guard try file.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == false else {
      return "Settings are managed by a link. No change made."
    }
    let original = try Data(contentsOf: file)
    guard let settings = try JSONSerialization.jsonObject(with: original) as? ObjectMap else {
      return "Unable to read settings."
    }
    if (settings["statusLine"] as? ObjectMap)?["command"] as? String == command {
      return "Already connected. See Quotas for the status of the latest Claude Code report."
    }
    guard settings["statusLine"] == nil else {
      return "Claude already has a status line. No change made."
    }
    var edited = settings
    edited["statusLine"] = ["type": "command", "command": command]
    let data = try JSONSerialization.data(
      withJSONObject: edited, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
    let backup = support.appendingPathComponent("settings-before-statusline-\(epoch()).json")
    try original.write(to: backup, options: .withoutOverwriting)
    try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: backup.path)
    guard try Data(contentsOf: file) == original else {
      return "Settings changed during setup. No change made."
    }
    try data.write(to: file, options: .atomic)
    return
      "Claude connected. Quotas appear when Claude Code next sends a status update with rate limits."
  } catch { return "No connection. " + error.localizedDescription }
}
