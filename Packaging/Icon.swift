// Generate the menu meter's waveform and segmented dial as a multi-resolution Finder icon.
import AppKit
let output = URL(fileURLWithPath: CommandLine.arguments[1],isDirectory:true)
func color(_ hex:Int) -> NSColor {
  NSColor(srgbRed:CGFloat(hex >> 16)/255,green:CGFloat(hex >> 8 & 255)/255,blue:CGFloat(hex & 255)/255,alpha:1)
}
func paint(_ pixels:Int) {
  let scale = CGFloat(pixels)/1024
  let context = NSGraphicsContext.current!.cgContext
  context.scaleBy(x:scale,y:scale)
  let tile = NSBezierPath(roundedRect:NSRect(x:100,y:100,width:824,height:824),xRadius:187,yRadius:187)
  context.saveGState()
  context.setShadow(offset:CGSize(width:0,height:-15),blur:30,color:NSColor.black.withAlphaComponent(0.35).cgColor)
  color(0x101526).setFill()
  tile.fill()
  context.restoreGState()
  NSGradient(colors:[color(0x0a1123),color(0x172642),color(0x254665)])!.draw(in:tile,angle:70)
  color(0x43617a).setStroke()
  tile.lineWidth = 6
  tile.stroke()
  func dial(_ a:CGFloat,_ b:CGFloat,_ tint:Int) {
    let p=NSBezierPath()
    p.appendArc(withCenter:NSPoint(x:512,y:505),radius:281,startAngle:a,endAngle:b,clockwise:true)
    p.lineWidth = pixels < 64 ? 78 : 62
    p.lineCapStyle = .round
    color(tint).setStroke()
    p.stroke()
  }
  dial(219,130,0x45edc3)
  dial(110,54,0x5dcafa)
  dial(34,-39,0xa493ff)
  let pulse = NSBezierPath()
  pulse.move(to:NSPoint(x:327,y:460))
  for (x,y) in [(403,460),(474,618),(550,337),(618,490),(696,490)] {
    pulse.line(to:NSPoint(x:x,y:y))
  }
  pulse.lineWidth = pixels < 64 ? 66 : 54
  pulse.lineCapStyle = .round
  pulse.lineJoinStyle = .round
  color(0xefffff).setStroke()
  pulse.stroke()
}
for size in [16,32,128,256,512] {
  for factor in [1,2] {
    let px = size * factor
    let rep = NSBitmapImageRep(bitmapDataPlanes:nil,pixelsWide:px,pixelsHigh:px,bitsPerSample:8,samplesPerPixel:4,hasAlpha:true,isPlanar:false,colorSpaceName:.deviceRGB,bytesPerRow:0,bitsPerPixel:0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep:rep)!
    paint(px)
    NSGraphicsContext.restoreGraphicsState()
    let suffix = factor == 2 ? "@2x" : ""
    let name = "icon_\(size)x\(size)\(suffix).png"
    try rep.representation(using:.png,properties:[:])!.write(to:output.appendingPathComponent(name))
  }
}
// Each modern ICNS entry is a four-byte type, a big-endian length, and PNG data.
func chunk(_ id:String,_ bytes:Data) -> Data {
  var length = UInt32(bytes.count + 8).bigEndian
  return Data(id.utf8) + withUnsafeBytes(of:&length) { Data($0) } + bytes
}
var chunks = Data()
for (name,tag) in [("16x16","icp4"),("16x16@2x","ic11"),("32x32","icp5"),("32x32@2x","ic12"),
  ("128x128","ic07"),("128x128@2x","ic13"),("256x256","ic08"),("256x256@2x","ic14"),
  ("512x512","ic09"),("512x512@2x","ic10")] {
  let file = output.appendingPathComponent("icon_\(name).png")
  chunks.append(chunk(tag,try Data(contentsOf:file)))
}
let destination = URL(fileURLWithPath:CommandLine.arguments[2])
try chunk("icns",chunks).write(to:destination)
guard NSImage(contentsOf:destination) != nil else { fatalError("Failed to decode app icon") }
