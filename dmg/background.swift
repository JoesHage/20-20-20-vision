import AppKit
import SwiftUI

struct ClosedEyesPattern: Shape {
    let gaps = [
        CGRect(x: 150, y: 36, width: 300, height: 32),
        CGRect(x: 270, y: 155, width: 60, height: 50),
        CGRect(x: 105, y: 308, width: 390, height: 40),
        // Finder draws the icons and their names here.
        CGRect(x: 90, y: 120, width: 120, height: 142),
        CGRect(x: 390, y: 120, width: 120, height: 142),
    ]

    func path(in r: CGRect) -> Path {
        var p = Path()
        for row in 0..<Int(r.height / 37) {
            let shift: CGFloat = row.isMultiple(of: 2) ? 0 : 37.5
            for column in -1...Int(r.width / 75) {
                let y = CGFloat(row) * 37 + 15
                let left = CGFloat(column) * 75 + shift + 23
                let pair = CGRect(x: left - 2, y: y - 2, width: 33, height: 9)
                if gaps.contains(where: { $0.intersects(pair) }) { continue }
                for eye in [0.0, 17.0] {
                    let x = left + eye
                    p.move(to: CGPoint(x: x, y: y))
                    p.addCurve(
                        to: CGPoint(x: x + 11.4, y: y),
                        control1: CGPoint(x: x + 2.5, y: y + 6.2), control2: CGPoint(x: x + 8.9, y: y + 6.2)
                    )
                }
            }
        }
        return p
    }
}

struct Background: View {
    // Larger than the 600 x 370 window so that enlarging it doesn't uncover blank space.
    let canvas = CGSize(width: 1400, height: 900)
    let ink = Color(red: 0.16, green: 0.30, blue: 0.38)

    var body: some View {
        ZStack {
            LinearGradient(
                colors: [Color(red: 0.93, green: 0.97, blue: 0.97), Color(red: 0.74, green: 0.86, blue: 0.89)],
                startPoint: .top, endPoint: UnitPoint(x: 0.5, y: 370 / canvas.height)
            )
            ClosedEyesPattern()
                .stroke(Color(red: 0.36, green: 0.56, blue: 0.66), style: StrokeStyle(lineWidth: 2.3, lineCap: .round))
                .opacity(0.22)
            Text("Drag Glance to Applications")
                .font(.system(size: 22, weight: .semibold, design: .rounded))
                .position(x: 300, y: 52)
            Image(systemName: "arrow.right")
                .font(.system(size: 40, weight: .semibold))
                .opacity(0.55)
                .position(x: 300, y: 180)
            VStack(spacing: 3) {
                Text("macOS will block it the first time you open it.")
                Text("Allow it in System Settings → Privacy & Security → Open Anyway.")
            }
            .font(.system(size: 12))
            .opacity(0.8)
            .position(x: 300, y: 330)
        }
        .foregroundStyle(ink)
        .frame(width: canvas.width, height: canvas.height)
    }
}

try MainActor.assumeIsolated {
    for (scale, name) in [(1.0, "background.png"), (2.0, "background@2x.png")] {
        let renderer = ImageRenderer(content: Background())
        renderer.scale = scale
        let png = NSBitmapImageRep(cgImage: renderer.cgImage!).representation(using: .png, properties: [:])!
        try png.write(to: URL(fileURLWithPath: CommandLine.arguments[1]).appending(path: name))
    }
}
