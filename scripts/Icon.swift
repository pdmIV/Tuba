import AppKit

let folder = URL(fileURLWithPath: "Tuba/Assets.xcassets/AppIcon.appiconset")
try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
let meta = #"{"info":{"author":"xcode","version":1}}"#
try Data(meta.utf8).write(to: folder.deletingLastPathComponent().appendingPathComponent("Contents.json"))
let contents = #"{"images":[{"filename":"Icon.png","idiom":"universal","platform":"ios","size":"1024x1024"}],"info":{"author":"xcode","version":1}}"#
try Data(contents.utf8).write(to: folder.appendingPathComponent("Contents.json"))
let space = CGColorSpaceCreateDeviceRGB()
let c = CGContext(data: nil, width: 1024, height: 1024, bitsPerComponent: 8,
                  bytesPerRow: 4096, space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
let colors = [CGColor(red: 0.12, green: 0.09, blue: 0.13, alpha: 1),
              CGColor(red: 0.01, green: 0.01, blue: 0.02, alpha: 1)]
c.drawLinearGradient(CGGradient(colorsSpace: space, colors: colors as CFArray, locations: nil)!,
                     start: CGPoint(x: 0, y: 1024), end: CGPoint(x: 1024, y: 0), options: [])
c.setLineCap(.round)
c.setLineJoin(.round)
c.setStrokeColor(CGColor(red: 1, green: 0.21, blue: 0.25, alpha: 1))
c.setLineWidth(112)
c.move(to: CGPoint(x: 330, y: 785))
c.addLine(to: CGPoint(x: 803, y: 512))
c.addLine(to: CGPoint(x: 330, y: 239))
c.closePath()
c.strokePath()
c.setStrokeColor(CGColor(gray: 1, alpha: 1))
c.setLineWidth(66)
c.move(to: CGPoint(x: 333, y: 608))
c.addLine(to: CGPoint(x: 529, y: 608))
c.move(to: CGPoint(x: 431, y: 608))
c.addLine(to: CGPoint(x: 431, y: 401))
c.strokePath()
let rep = NSBitmapImageRep(cgImage: c.makeImage()!)
try rep.representation(using: .png, properties: [:])!.write(to: folder.appendingPathComponent("Icon.png"))
