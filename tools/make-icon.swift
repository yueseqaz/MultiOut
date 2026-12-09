#!/usr/bin/env swift
// 生成 MultiOut 的 AppIcon.iconset（纯 CoreGraphics，无第三方依赖）
// 用法: swift tools/make-icon.swift Resources/AppIcon.iconset
import AppKit

let outputPath = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "Resources/AppIcon.iconset"
try? FileManager.default.createDirectory(atPath: outputPath, withIntermediateDirectories: true)

func color(_ hex: UInt32, _ alpha: CGFloat = 1) -> NSColor {
    NSColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
            green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255,
            alpha: alpha)
}

/// 喇叭 + 声波，声波数量随尺寸变化，保证 16px 下也不糊成一团
func drawIcon(size: CGFloat) -> NSImage {
    let image = NSImage(size: NSSize(width: size, height: size))
    image.lockFocus()
    defer { image.unlockFocus() }

    guard let ctx = NSGraphicsContext.current?.cgContext else { return image }
    ctx.setShouldAntialias(true)
    ctx.interpolationQuality = .high

    // 背景：macOS 图标规范，四周留白 + 连续圆角
    let inset = size * 0.085
    let rect = CGRect(x: inset, y: inset, width: size - inset * 2, height: size - inset * 2)
    let radius = rect.width * 0.2237
    let background = NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)

    let gradient = NSGradient(colors: [color(0x3E4FD6), color(0x18B6DC)])!
    gradient.draw(in: background, angle: -90)

    // 左上角高光
    let highlight = NSGradient(colors: [color(0xFFFFFF, 0.22), color(0xFFFFFF, 0)])!
    highlight.draw(in: background, relativeCenterPosition: NSPoint(x: -0.35, y: 0.45))

    // 描边：让图标在浅色背景上也有轮廓
    color(0xFFFFFF, 0.18).setStroke()
    background.lineWidth = max(1, size * 0.006)
    background.stroke()

    // 前景几何：以背景方框为坐标系
    let s = rect.width
    let originX = rect.minX
    let originY = rect.minY
    func point(_ x: CGFloat, _ y: CGFloat) -> NSPoint {
        NSPoint(x: originX + s * x, y: originY + s * y)
    }

    let isSmall = size <= 32
    let isMedium = size <= 64

    // 喇叭本体（左侧，作为"音源"）
    let bodyLeft: CGFloat = isSmall ? 0.15 : 0.16
    let bodyRight: CGFloat = isSmall ? 0.25 : 0.27
    let coneRight: CGFloat = isSmall ? 0.40 : 0.40
    let halfHeight: CGFloat = isSmall ? 0.155 : 0.145
    let speaker = NSBezierPath()
    speaker.move(to: point(bodyLeft, 0.5 - halfHeight * 0.55))
    speaker.line(to: point(bodyRight, 0.5 - halfHeight * 0.55))
    speaker.line(to: point(coneRight, 0.5 - halfHeight * 1.35))
    speaker.line(to: point(coneRight, 0.5 + halfHeight * 1.35))
    speaker.line(to: point(bodyRight, 0.5 + halfHeight * 0.55))
    speaker.line(to: point(bodyLeft, 0.5 + halfHeight * 0.55))
    speaker.close()
    speaker.lineJoinStyle = .round
    color(0xFFFFFF).setFill()
    speaker.fill()

    // 三路输出：大尺寸画"分叉线 + 端点"，小尺寸只保留三个端点，避免糊成一团
    let endpoints: [(CGFloat, CGFloat)] = [(0.735, 0.245), (0.775, 0.5), (0.735, 0.755)]
    let start = point(coneRight + 0.01, 0.5)
    let lineWidth = s * (isMedium ? 0.07 : 0.042)
    let dotRadius = s * (isSmall ? 0.088 : (isMedium ? 0.068 : 0.052))

    if !isSmall {
        for (x, y) in endpoints {
            let line = NSBezierPath()
            line.move(to: start)
            line.line(to: point(x, y))
            line.lineWidth = lineWidth
            line.lineCapStyle = .round
            color(0xFFFFFF, 0.92).setStroke()
            line.stroke()
        }
    }
    for (index, (x, y)) in endpoints.enumerated() {
        let alpha: CGFloat = index == 1 ? 1.0 : 0.85
        let dot = NSBezierPath(ovalIn: NSRect(x: originX + s * x - dotRadius,
                                              y: originY + s * y - dotRadius,
                                              width: dotRadius * 2, height: dotRadius * 2))
        color(0xFFFFFF, alpha).setFill()
        dot.fill()
    }

    return image
}

func writePNG(size: Int, to path: String) {
    let image = drawIcon(size: CGFloat(size))
    guard let tiff = image.tiffRepresentation,
          let rep = NSBitmapImageRep(data: tiff),
          let data = rep.representation(using: .png, properties: [:]) else {
        print("✗ 生成失败: \(path)")
        exit(1)
    }
    try? data.write(to: URL(fileURLWithPath: path))
}

let variants: [(String, Int)] = [
    ("icon_16x16.png", 16), ("icon_16x16@2x.png", 32),
    ("icon_32x32.png", 32), ("icon_32x32@2x.png", 64),
    ("icon_128x128.png", 128), ("icon_128x128@2x.png", 256),
    ("icon_256x256.png", 256), ("icon_256x256@2x.png", 512),
    ("icon_512x512.png", 512), ("icon_512x512@2x.png", 1024),
]

for (name, size) in variants {
    writePNG(size: size, to: "\(outputPath)/\(name)")
}
print("✓ 已生成 \(variants.count) 个尺寸 → \(outputPath)")
