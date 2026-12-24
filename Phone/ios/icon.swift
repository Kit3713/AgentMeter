// Draws the app icon: swift icon.swift <out.png>
import AppKit
let n = 1024, c = CGContext(data: nil, width: n, height: n, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
func color(_ h: UInt32, _ a: CGFloat = 1) -> CGColor { CGColor(srgbRed: CGFloat(h >> 16 & 255) / 255, green: CGFloat(h >> 8 & 255) / 255, blue: CGFloat(h & 255) / 255, alpha: a) }
c.setFillColor(color(0x12151D)); c.fill(CGRect(x: 0, y: 0, width: n, height: n))
let mid = CGPoint(x: 512, y: 450), start = CGFloat.pi * 1.2, end = -CGFloat.pi * 0.2, now = start + (end - start) * 0.68
c.setLineCap(.round); c.setLineWidth(84)
c.setStrokeColor(color(0xFFFFFF, 0.13)); c.addArc(center: mid, radius: 320, startAngle: start, endAngle: end, clockwise: true); c.strokePath()
c.setStrokeColor(color(0x5CE1CA)); c.addArc(center: mid, radius: 320, startAngle: start, endAngle: now, clockwise: true); c.strokePath()
c.setLineWidth(46); c.setStrokeColor(color(0xFFFFFF)); c.move(to: mid); c.addLine(to: CGPoint(x: mid.x + cos(now) * 205, y: mid.y + sin(now) * 205)); c.strokePath()
c.setFillColor(color(0xFFFFFF)); c.fillEllipse(in: CGRect(x: mid.x - 54, y: mid.y - 54, width: 108, height: 108))
try! NSBitmapImageRep(cgImage: c.makeImage()!).representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
