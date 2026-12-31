import AppKit
import SwiftUI

struct ClosedEye: Shape {
    func path(in r: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: r.minX, y: r.minY))
        p.addCurve(
            to: CGPoint(x: r.maxX, y: r.minY),
            control1: CGPoint(x: r.minX + r.width * 0.22, y: r.maxY),
            control2: CGPoint(x: r.maxX - r.width * 0.22, y: r.maxY)
        )
        return p
    }
}

struct Logo: View {
    var body: some View {
        HStack(spacing: 112) {
            ForEach(0..<2, id: \.self) { _ in
                ClosedEye()
                    .stroke(Color(red: 1, green: 0.98, blue: 0.94), style: StrokeStyle(lineWidth: 46, lineCap: .round, lineJoin: .round))
                    .frame(width: 228, height: 124)
            }
        }
        .frame(width: 824, height: 824)
        .background(LinearGradient(
            colors: [Color(red: 0.56, green: 0.76, blue: 0.78), Color(red: 0.36, green: 0.56, blue: 0.66)],
            startPoint: .top, endPoint: .bottom
        ))
        .clipShape(RoundedRectangle(cornerRadius: 185, style: .continuous))
        .frame(width: 1024, height: 1024)
    }
}

@MainActor func write(_ pixels: Int, to path: String) throws {
    let renderer = ImageRenderer(content: Logo())
    renderer.scale = CGFloat(pixels) / 1024
    let png = NSBitmapImageRep(cgImage: renderer.cgImage!).representation(using: .png, properties: [:])!
    try png.write(to: URL(fileURLWithPath: path))
}

try MainActor.assumeIsolated {
    let out = CommandLine.arguments[1]
    try write(1024, to: "\(out)/logo.png")
    for size in [16, 32, 128, 256, 512] {
        try write(size, to: "\(out)/AppIcon.iconset/icon_\(size)x\(size).png")
        try write(size * 2, to: "\(out)/AppIcon.iconset/icon_\(size)x\(size)@2x.png")
    }
}
