import AppKit
import Foundation

let out = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()
    .appendingPathComponent("assets")
    .path
let apps: [(String, String)] = [
    ("finder", "/System/Library/CoreServices/Finder.app"),
    ("safari", "/System/Cryptexes/App/System/Applications/Safari.app"),
    ("chrome", "/Applications/Google Chrome.app"),
    ("xcode", "/Applications/Xcode.app"),
    ("terminal", "/System/Applications/Utilities/Terminal.app"),
    ("cursor", "/Applications/Cursor.app"),
    ("hammerspoon", "/Applications/Hammerspoon.app"),
    ("claude", "/Applications/Claude.app"),
    ("chatgpt", "/Applications/ChatGPT.app"),
    ("notes", "/System/Applications/Notes.app"),
    ("appstore", "/System/Applications/App Store.app"),
    ("settings", "/System/Applications/System Settings.app"),
    ("activity", "/System/Applications/Utilities/Activity Monitor.app"),
    ("wechat", "/Applications/WeChat.app"),
    ("netease", "/Applications/NeteaseMusic.app"),
    ("trash", "/System/Library/CoreServices/CoreTypes.bundle/Contents/Resources/TrashIcon.icns"),
]

for (name, path) in apps {
    let image = name == "trash"
        ? (NSImage(contentsOfFile: path) ?? NSWorkspace.shared.icon(forFile: path))
        : NSWorkspace.shared.icon(forFile: path)
    image.size = NSSize(width: 128, height: 128)
    guard let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: 128, pixelsHigh: 128,
        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
        colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
    ) else { continue }
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    image.draw(in: NSRect(x: 0, y: 0, width: 128, height: 128),
               from: .zero, operation: .sourceOver, fraction: 1.0)
    NSGraphicsContext.restoreGraphicsState()
    if let data = rep.representation(using: .png, properties: [:]) {
        try? data.write(to: URL(fileURLWithPath: "\(out)/icon-\(name).png"))
        print("wrote icon-\(name).png")
    }
}
