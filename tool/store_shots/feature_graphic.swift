// Builds the Play feature graphic (1024x500, no alpha) from a background photo:
// the photo fills the frame (centre crop), a dark fade on the left keeps the
// text readable, then the app icon, "XChat" and a two-line tagline.
//
// usage: swift feature_graphic.swift <background.png> <icon.png> <out.jpg> <lang> <line1> <line2>
// The subject of the photo should sit in the right 60%: Play draws the video
// play button in the middle and the text block takes the left ~40%.
import AppKit

let a = CommandLine.arguments
guard a.count == 7 else {
    FileHandle.standardError.write("usage: feature_graphic.swift bg icon out lang line1 line2\n".data(using: .utf8)!)
    exit(2)
}
let (bgPath, iconPath, outPath, lang, line1, line2) = (a[1], a[2], a[3], a[4], a[5], a[6])
let W: CGFloat = 1024, H: CGFloat = 500
let rtl = ["ar", "fa", "he", "iw", "ur"].contains(lang)

func font(_ size: CGFloat, bold: Bool) -> NSFont {
    let ct = CTFontCreateUIFontForLanguage(bold ? .emphasizedSystem : .system, size, lang as CFString)!
    return ct as NSFont
}

let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(W), pixelsHigh: Int(H),
                           // NSGraphicsContext needs an alpha channel; JPEG output drops it.
                           bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                           colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
let ctx = NSGraphicsContext.current!.cgContext
ctx.interpolationQuality = .high

// Background: aspect-fill, centred.
let bg = NSImage(contentsOfFile: bgPath)!
let s = max(W / bg.size.width, H / bg.size.height)
let bw = bg.size.width * s, bh = bg.size.height * s
bg.draw(in: NSRect(x: (W - bw) / 2, y: (H - bh) / 2, width: bw, height: bh))

// Left fade for legibility.
let fade = NSGradient(colors: [NSColor(white: 0, alpha: 0.62), NSColor(white: 0, alpha: 0.35), NSColor(white: 0, alpha: 0)],
                      atLocations: [0, 0.32, 0.6], colorSpace: .deviceRGB)!
fade.draw(in: NSRect(x: 0, y: 0, width: W, height: H), angle: 0)

// Text block on the left, vertically centred.
// RTL text is right-aligned, so keep its block narrower: the icon must stay
// clear of the play button Play draws in the middle when there is a video.
let left: CGFloat = 64, blockW: CGFloat = rtl ? 340 : 400
let iconSize: CGFloat = 84
let titleFont = NSFont.systemFont(ofSize: 64, weight: .heavy)
let lavender = NSColor(srgbRed: 0xD6 / 255.0, green: 0xC8 / 255.0, blue: 0xFF / 255.0, alpha: 1)

let para = NSMutableParagraphStyle()
para.alignment = rtl ? .right : .left
para.baseWritingDirection = rtl ? .rightToLeft : .leftToRight
para.lineBreakMode = .byWordWrapping
// One size for both lines, shrunk until the longer one fits on a single line.
var lineSize: CGFloat = 34
func widest(_ size: CGFloat) -> CGFloat {
    [line1, line2].map { NSAttributedString(string: $0, attributes: [.font: font(size, bold: true)]).size().width }.max()!
}
while widest(lineSize) > blockW && lineSize > 24 { lineSize -= 1 }
let fitted = font(lineSize, bold: true)
let l1 = NSAttributedString(string: line1, attributes: [.font: fitted, .foregroundColor: NSColor.white, .paragraphStyle: para])
let l2 = NSAttributedString(string: line2, attributes: [.font: fitted, .foregroundColor: lavender, .paragraphStyle: para])
let h1 = l1.boundingRect(with: NSSize(width: blockW, height: 200), options: [.usesLineFragmentOrigin]).height
let h2 = l2.boundingRect(with: NSSize(width: blockW, height: 200), options: [.usesLineFragmentOrigin]).height
let gap: CGFloat = 26
let total = iconSize + gap + h1 + 4 + h2
var y = (H + total) / 2   // top of the block (AppKit origin is bottom-left)

// Icon + wordmark row.
let icon = NSImage(contentsOfFile: iconPath)!
let iconRect = NSRect(x: rtl ? left + blockW - iconSize : left, y: y - iconSize, width: iconSize, height: iconSize)
NSGraphicsContext.saveGraphicsState()
NSBezierPath(roundedRect: iconRect, xRadius: iconSize * 0.22, yRadius: iconSize * 0.22).addClip()
icon.draw(in: iconRect)
NSGraphicsContext.restoreGraphicsState()
let title = NSAttributedString(string: "XChat", attributes: [.font: titleFont, .foregroundColor: NSColor.white])
let tw = title.size().width, th = title.size().height
let tx = rtl ? iconRect.minX - 20 - tw : iconRect.maxX + 20
title.draw(at: NSPoint(x: tx, y: iconRect.midY - th / 2))
y -= iconSize + gap

l1.draw(with: NSRect(x: left, y: y - h1, width: blockW, height: h1), options: [.usesLineFragmentOrigin])
y -= h1 + 4
l2.draw(with: NSRect(x: left, y: y - h2, width: blockW, height: h2), options: [.usesLineFragmentOrigin])

NSGraphicsContext.restoreGraphicsState()
try! rep.representation(using: .jpeg, properties: [.compressionFactor: 0.92])!.write(to: URL(fileURLWithPath: outPath))
print("wrote \(outPath)")
