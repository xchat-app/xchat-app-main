// Still layers for the Play promo video (1920x1080), drawn with CoreText so any
// language works: background, rounded phone mask, one caption layer per
// screen (headlines from captions.json, the same as the screenshots), the
// opening line and the end card.
//
//   swift tool/store_shots/promo_frames.swift <lang> <out dir> <icon.png> <opening line 1> <opening line 2> <end line 1> <end line 2>
import AppKit

let a = CommandLine.arguments
guard a.count == 8 else { print("usage: promo_frames.swift lang outdir icon open1 open2 end1 end2"); exit(2) }
let (lang, out, iconPath) = (a[1], a[2], a[3])
let (open1, open2, end1, end2) = (a[4], a[5], a[6], a[7])
let W: CGFloat = 1920, H: CGFloat = 1080
let rtl = ["ar", "fa", "he", "iw", "ur"].contains(lang)
let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
let caps = (try! JSONSerialization.jsonObject(with: Data(contentsOf: repo.appendingPathComponent("tool/store_shots/captions.json"))) as! [String: Any])[lang] as! [String: String]
let lavender = NSColor(srgbRed: 0xC4 / 255.0, green: 0xB5 / 255.0, blue: 0xFD / 255.0, alpha: 1)
try? FileManager.default.createDirectory(atPath: out, withIntermediateDirectories: true)

func canvas(alpha: Bool, _ draw: () -> Void) -> NSBitmapImageRep {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(W), pixelsHigh: Int(H), bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                               bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    if !alpha { NSColor(srgbRed: 0x0E / 255.0, green: 0x0C / 255.0, blue: 0x16 / 255.0, alpha: 1).setFill(); NSRect(x: 0, y: 0, width: W, height: H).fill() }
    draw()
    NSGraphicsContext.restoreGraphicsState()
    return rep
}
func save(_ rep: NSBitmapImageRep, _ name: String) {
    try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: "\(out)/\(name).png"))
}
// App language codes → font language (Traditional Chinese needs its own glyphs).
let fontLang = ["zh": "zh-Hans", "zh_tw": "zh-Hant"][lang] ?? lang
func font(_ size: CGFloat) -> NSFont { CTFontCreateUIFontForLanguage(.emphasizedSystem, size, fontLang as CFString)! as NSFont }
func glow(_ c: NSColor, _ x: CGFloat, _ y: CGFloat, _ r: CGFloat) {
    NSGradient(colors: [c.withAlphaComponent(0.32), c.withAlphaComponent(0)])!
        .draw(fromCenter: NSPoint(x: x, y: y), radius: 0, toCenter: NSPoint(x: x, y: y), radius: r, options: [])
}
let indigo = NSColor(srgbRed: 0x81 / 255.0, green: 0x8C / 255.0, blue: 0xF8 / 255.0, alpha: 1)
let violet = NSColor(srgbRed: 0xC0 / 255.0, green: 0x84 / 255.0, blue: 0xFC / 255.0, alpha: 1)

/// Two lines (white, lavender) in a left block, shrunk until each fits one
/// line, but to no less than 3/4 of the start size: a line still too long
/// then breaks in two near its middle (or wraps, in languages without spaces).
func headline(_ l1: String, _ l2: String, box: NSRect, size start: CGFloat, align center: Bool = false, only: Int = 0) {
    let para = NSMutableParagraphStyle()
    para.alignment = center ? .center : (rtl ? .right : .left)
    para.baseWritingDirection = rtl ? .rightToLeft : .leftToRight
    var size = start
    let floor = (start * 0.75).rounded()
    func w(_ s: String) -> CGFloat { NSAttributedString(string: s, attributes: [.font: font(size)]).size().width }
    while max(w(l1), w(l2)) > box.width && size > floor { size -= 2 }
    let lineH = size * 1.25
    func balanced(_ s: String) -> String {
        let words = s.split(separator: " ").map(String.init)
        guard w(s) > box.width, words.count > 1 else { return s }
        let splits = (1..<words.count).map { (words[..<$0].joined(separator: " "), words[$0...].joined(separator: " ")) }
        let best = splits.min { max(w($0.0), w($0.1)) < max(w($1.0), w($1.1)) }!
        return best.0 + "\n" + best.1
    }
    let (s1, s2) = (balanced(l1), balanced(l2))
    let wraps = max(w(l1), w(l2)) > box.width
    if wraps { para.minimumLineHeight = lineH; para.maximumLineHeight = lineH }
    let t1 = NSAttributedString(string: s1, attributes: [.font: font(size), .foregroundColor: NSColor.white, .paragraphStyle: para])
    let t2 = NSAttributedString(string: s2, attributes: [.font: font(size), .foregroundColor: lavender, .paragraphStyle: para])
    func height(_ t: NSAttributedString) -> CGFloat {
        guard wraps else { return lineH }
        let h = t.boundingRect(with: NSSize(width: box.width, height: 10_000), options: [.usesLineFragmentOrigin]).height
        return max(1, (h / lineH).rounded()) * lineH
    }
    let (h1, h2) = (height(t1), height(t2))
    let top = box.midY + (h1 + h2) / 2
    if only != 2 { t1.draw(with: NSRect(x: box.minX, y: top - h1, width: box.width, height: h1), options: [.usesLineFragmentOrigin]) }
    if only != 1 { t2.draw(with: NSRect(x: box.minX, y: top - h1 - h2, width: box.width, height: h2), options: [.usesLineFragmentOrigin]) }
}

// Background with the screenshots' glow, the phone on the right.
save(canvas(alpha: false) { glow(indigo, W * 0.18, H * 0.75, 900); glow(violet, W * 0.82, H * 0.25, 800) }, "bg")

// Phone mask: 432x960 rounded rectangle (white = visible).
let phoneW = 432, phoneH = 960
let mask = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: phoneW, pixelsHigh: phoneH, bitsPerSample: 8, samplesPerPixel: 4,
                            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: mask)
NSColor.black.setFill(); NSRect(x: 0, y: 0, width: phoneW, height: phoneH).fill()
NSColor.white.setFill(); NSBezierPath(roundedRect: NSRect(x: 0, y: 0, width: phoneW, height: phoneH), xRadius: 38, yRadius: 38).fill()
NSGraphicsContext.restoreGraphicsState()
try! mask.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: "\(out)/mask.png"))

// One caption layer per screen, left of the phone (or right of it for RTL).
let capBox = rtl ? NSRect(x: 900, y: 0, width: 860, height: H) : NSRect(x: 150, y: 0, width: 860, height: H)
// Each line on its own layer too, so the video can bring them in one by one.
for key in ["private", "group", "delete", "calls", "invite"] {
    let (l1, l2) = (caps["\(key)_line_1"]!, caps["\(key)_line_2"]!)
    save(canvas(alpha: true) { headline(l1, l2, box: capBox, size: 92) }, "cap_\(key)")
    for n in [1, 2] { save(canvas(alpha: true) { headline(l1, l2, box: capBox, size: 92, only: n) }, "cap_\(key)_\(n)") }
}

// Opening line over the photo, with a dark fade behind it (shade and each line
// on separate layers as well).
let openBox = rtl ? NSRect(x: 960, y: 0, width: 820, height: H) : NSRect(x: 140, y: 0, width: 820, height: H)
func shade() {
    let fade = NSGradient(colors: [NSColor(white: 0, alpha: 0.65), NSColor(white: 0, alpha: 0)])!
    fade.draw(in: NSRect(x: 0, y: 0, width: W, height: H), angle: rtl ? 180 : 0)
}
save(canvas(alpha: true) { shade(); headline(open1, open2, box: openBox, size: 96) }, "opening")
save(canvas(alpha: true) { shade() }, "opening_shade")
for n in [1, 2] { save(canvas(alpha: true) { headline(open1, open2, box: openBox, size: 96, only: n) }, "opening_\(n)") }

// End card: icon, name, two lines, centred. Also as three layers (glow
// background, icon, text) for the animated version.
func endIcon() {
    let icon = NSImage(contentsOfFile: iconPath)!
    let s: CGFloat = 200, r = NSRect(x: (W - s) / 2, y: H * 0.56, width: s, height: s)
    NSGraphicsContext.saveGraphicsState()
    NSBezierPath(roundedRect: r, xRadius: s * 0.22, yRadius: s * 0.22).addClip(); icon.draw(in: r)
    NSGraphicsContext.restoreGraphicsState()
}
func endText() {
    let title = NSAttributedString(string: "XChat", attributes: [.font: NSFont.systemFont(ofSize: 110, weight: .heavy), .foregroundColor: NSColor.white])
    title.draw(at: NSPoint(x: (W - title.size().width) / 2, y: H * 0.38))
    headline(end1, end2, box: NSRect(x: 260, y: H * 0.08, width: W - 520, height: H * 0.3), size: 58, align: true)
}
func endGlow() { glow(indigo, W * 0.3, H * 0.6, 900); glow(violet, W * 0.7, H * 0.4, 800) }
save(canvas(alpha: false) { endGlow(); endIcon(); endText() }, "end")
save(canvas(alpha: false) { endGlow() }, "end_bg")
save(canvas(alpha: true) { endIcon() }, "end_icon")
save(canvas(alpha: true) { endText() }, "end_text")
print("layers in \(out)")
