// Vẽ icon Claude Monitor (ba "dòng session": chấm trạng thái + thanh) bằng CoreGraphics cho từng cỡ iconset.
// Dùng: swift scripts/make-icon.swift <outdir>
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

func rgb(_ hex: UInt32, _ a: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255, alpha: a)
}

/// Squircle (superellipse) – xấp xỉ continuous corner của macOS.
func squircle(_ r: CGRect, n: CGFloat = 4.6) -> CGPath {
    let p = CGMutablePath()
    let steps = 720
    for i in 0..<steps {
        let t = CGFloat(i) / CGFloat(steps) * 2 * .pi
        let c = cos(t), s = sin(t)
        let x = r.midX + r.width / 2 * (c < 0 ? -1 : 1) * pow(abs(c), 2 / n)
        let y = r.midY + r.height / 2 * (s < 0 ? -1 : 1) * pow(abs(s), 2 / n)
        i == 0 ? p.move(to: CGPoint(x: x, y: y)) : p.addLine(to: CGPoint(x: x, y: y))
    }
    p.closeSubpath()
    return p
}

/// Một dòng session: khung chấm trạng thái + khung thanh, theo hệ toạ độ 1024 (gốc dưới-trái).
struct Row {
    var dot: CGRect
    var bar: CGRect
}

struct Layout {
    var tile: CGRect
    var rows: [Row]        // từ trên xuống
}

/// Cỡ nhỏ khai báo theo pixel thật (y tính từ trên xuống) để mép chấm và thanh rơi đúng biên pixel.
func pixelLayout(_ px: CGFloat, inset: CGFloat, tops: [CGFloat], dotX: CGFloat, dotW: CGFloat, dotH: CGFloat,
                 barX: CGFloat, barWidths: [CGFloat], barH: CGFloat) -> Layout {
    let u = 1024 / px
    func rect(_ x: CGFloat, _ top: CGFloat, _ w: CGFloat, _ h: CGFloat) -> CGRect {
        CGRect(x: x * u, y: (px - top - h) * u, width: w * u, height: h * u)
    }
    return Layout(tile: rect(inset, inset, px - 2 * inset, px - 2 * inset),
                  rows: zip(tops, barWidths).map { top, w in
                      Row(dot: rect(dotX, top, dotW, dotH), bar: rect(barX, top + (dotH - barH) / 2, w, barH))
                  })
}

func layout(for px: Int) -> Layout {
    switch px {
    case ...16:
        return pixelLayout(16, inset: 1, tops: [3, 7, 11], dotX: 3, dotW: 3, dotH: 2,
                           barX: 7, barWidths: [6, 4, 5], barH: 2)
    case ...32:
        return pixelLayout(32, inset: 2, tops: [5, 13, 21], dotX: 5, dotW: 6, dotH: 6,
                           barX: 13, barWidths: [14, 9, 12], barH: 4)
    default:
        let r: CGFloat = 62, barH: CGFloat = 72
        let rows = zip([698, 512, 326] as [CGFloat], [416, 280, 352] as [CGFloat]).map { cy, w in
            Row(dot: CGRect(x: 214, y: cy - r, width: 2 * r, height: 2 * r),
                bar: CGRect(x: 394, y: cy - barH / 2, width: w, height: barH))
        }
        return Layout(tile: CGRect(x: 100, y: 100, width: 824, height: 824), rows: rows)
    }
}

// cùng bộ màu trạng thái trong app: xanh lá = đang chạy, cam = chờ input, tím = cần xác nhận
let dotColors: [UInt32] = [0x3DDC84, 0xFF9F38, 0xA584FF]

func render(size px: Int) -> CGImage {
    let space = CGColorSpace(name: CGColorSpace.sRGB)!
    let ctx = CGContext(data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: 0,
                        space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.interpolationQuality = .high
    let k = CGFloat(px) / 1024
    ctx.scaleBy(x: k, y: k)
    let small = px <= 32
    let l = layout(for: px)

    func gradient(_ colors: [CGColor]) -> CGGradient {
        CGGradient(colorsSpace: space, colors: colors as CFArray, locations: nil)!
    }
    func pill(_ r: CGRect, radius: CGFloat, _ color: CGColor) {
        ctx.setFillColor(color)
        ctx.addPath(CGPath(roundedRect: r, cornerWidth: radius, cornerHeight: radius, transform: nil))
        ctx.fillPath()
    }

    // --- Nền: squircle xanh than (offset/blur bóng phải tự nhân k vì CG không scale theo CTM)
    let bg = squircle(l.tile)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -12 * k), blur: 28 * k, color: rgb(0x000000, 0.35))
    ctx.setFillColor(rgb(0x131922))
    ctx.addPath(bg); ctx.fillPath()
    ctx.restoreGState()

    ctx.saveGState()
    ctx.addPath(bg); ctx.clip()
    ctx.drawLinearGradient(gradient([rgb(0x26303F), rgb(0x131922)]),
                           start: CGPoint(x: 512, y: l.tile.maxY), end: CGPoint(x: 512, y: l.tile.minY),
                           options: [])
    if !small {
        // viền sáng mảnh bên trong mép tile, để tile không chìm vào nền tối
        ctx.setStrokeColor(rgb(0xDCE8FF, 0.14)); ctx.setLineWidth(8)
        ctx.addPath(bg); ctx.strokePath()
    }
    ctx.restoreGState()

    // --- Quầng sáng quanh chấm đầu (session đang chạy); cỡ nhỏ bỏ vì chỉ làm nhoè
    if !small {
        let d = l.rows[0].dot
        let c = CGPoint(x: d.midX, y: d.midY)
        ctx.drawRadialGradient(gradient([rgb(dotColors[0], 0.55), rgb(dotColors[0], 0)]),
                               startCenter: c, startRadius: d.width / 2 * 0.8,
                               endCenter: c, endRadius: d.width / 2 * 2.1, options: [])
    }

    // --- Ba dòng: chấm màu + thanh trắng ngà
    for (row, color) in zip(l.rows, dotColors) {
        // 16px: chấm vuông đặc, bo góc thì màu nhạt đi mất
        pill(row.dot, radius: px <= 16 ? 0 : row.dot.height / 2, rgb(color))
        pill(row.bar, radius: px <= 16 ? 0 : row.bar.height / 2, rgb(0xF4EFE4))
    }

    return ctx.makeImage()!
}

func writePNG(_ img: CGImage, to url: URL) {
    let d = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(d, img, nil)
    precondition(CGImageDestinationFinalize(d), "ghi PNG lỗi: \(url.path)")
}

guard CommandLine.arguments.count == 2 else {
    FileHandle.standardError.write(Data("Dùng: swift make-icon.swift <outdir>\n".utf8)); exit(1)
}
let out = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
for base in [16, 32, 128, 256, 512] {
    writePNG(render(size: base), to: out.appendingPathComponent("icon_\(base)x\(base).png"))
    writePNG(render(size: base * 2), to: out.appendingPathComponent("icon_\(base)x\(base)@2x.png"))
}
