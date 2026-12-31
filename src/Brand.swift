import AppKit
import SwiftUI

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
func drawBadges(_ i: Int, _ x: CGFloat) {
  if badges[i].isEmpty {
    (keys[i] as NSString).draw(
      at: NSPoint(x: x, y: 4),
      withAttributes: [.font: NSFont.systemFont(ofSize: 9), .foregroundColor: NSColor.labelColor])
  }
  for (j, name) in badges[i].enumerated() {
    let width: CGFloat = j == 0 ? 17 : 13
    let pos: CGFloat = x + (j == 0 ? 0 : 17)
    images[name]?.draw(in: NSRect(x: pos, y: (20 - width) / 2, width: width, height: width))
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
