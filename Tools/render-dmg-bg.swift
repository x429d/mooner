// Renders a Retina-ready background image for the Mooner DMG installer.
//
//   swiftc -O -parse-as-library Tools/render-dmg-bg.swift -o .build/dmgbg -framework AppKit -framework SwiftUI
//   .build/dmgbg /path/to/background.tiff [width] [height]
//
// Produces a multi-representation TIFF (1x + 2x) when the output ends in .tiff
// so Finder renders crisp graphics on both Retina and standard displays at
// exact logical point dimensions (default 660x400).

import AppKit
import SwiftUI

private struct DmgBackgroundView: View {
    let width: CGFloat
    let height: CGFloat

    private let stars: [(x: CGFloat, y: CGFloat, size: CGFloat, opacity: Double)] = [
        (0.08, 0.14, 1.4, 0.55),
        (0.15, 0.82, 1.1, 0.35),
        (0.23, 0.24, 1.6, 0.45),
        (0.31, 0.88, 1.2, 0.40),
        (0.38, 0.12, 1.8, 0.60),
        (0.47, 0.28, 1.0, 0.30),
        (0.56, 0.84, 1.5, 0.50),
        (0.64, 0.16, 1.1, 0.35),
        (0.74, 0.89, 1.4, 0.45),
        (0.83, 0.21, 1.7, 0.55),
        (0.91, 0.78, 1.2, 0.40),
        (0.94, 0.36, 1.0, 0.30),
        (0.06, 0.62, 1.2, 0.35),
        (0.49, 0.92, 1.1, 0.30),
        (0.71, 0.11, 1.3, 0.40),
        (0.88, 0.58, 1.1, 0.28)
    ]

    var body: some View {
        ZStack {
            LinearGradient(
                colors: [
                    Color(red: 0.045, green: 0.055, blue: 0.095),
                    Color(red: 0.025, green: 0.032, blue: 0.060)
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )

            RadialGradient(
                colors: [
                    Color(red: 0.25, green: 0.35, blue: 0.60).opacity(0.18),
                    Color.clear
                ],
                center: UnitPoint(x: 0.27, y: 0.48),
                startRadius: 10,
                endRadius: 240
            )

            Canvas { context, size in
                for star in stars {
                    let rect = CGRect(
                        x: star.x * size.width - star.size / 2,
                        y: star.y * size.height - star.size / 2,
                        width: star.size,
                        height: star.size
                    )
                    context.fill(
                        Path(ellipseIn: rect),
                        with: .color(.white.opacity(star.opacity))
                    )
                }
            }

            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    Text("Mooner")
                        .font(.system(size: 20, weight: .semibold, design: .rounded))
                        .foregroundStyle(.white.opacity(0.92))
                }
                .padding(.top, 28)

                Spacer()

                HStack(spacing: 10) {
                    RoundedRectangle(cornerRadius: 1)
                        .fill(
                            LinearGradient(
                                colors: [
                                    .white.opacity(0.12),
                                    .white.opacity(0.45)
                                ],
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                        )
                        .frame(width: 68, height: 2)

                    Image(systemName: "chevron.right")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.65))
                }
                .offset(y: -14)

                Spacer()

                Text("Drag Mooner into Applications to install")
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(.white.opacity(0.55))
                    .padding(.bottom, 22)
            }
        }
        .frame(width: width, height: height)
    }
}

@MainActor
private func renderBitmap(width: CGFloat, height: CGFloat, scale: CGFloat) -> NSBitmapImageRep? {
    let renderer = ImageRenderer(content: DmgBackgroundView(width: width, height: height))
    renderer.scale = scale
    guard let image = renderer.nsImage,
          let tiff = image.tiffRepresentation,
          let rep = NSBitmapImageRep(data: tiff) else {
        return nil
    }
    rep.size = NSSize(width: width, height: height)
    return rep
}

@main
struct RenderDmgBg {
    @MainActor
    static func main() {
        let args = CommandLine.arguments
        guard args.count >= 2 else {
            FileHandle.standardError.write(Data("usage: render-dmg-bg <out-file> [width] [height]\n".utf8))
            exit(1)
        }

        let outPath = args[1]
        let width = args.count >= 3 ? CGFloat(Double(args[2]) ?? 660) : 660
        let height = args.count >= 4 ? CGFloat(Double(args[3]) ?? 400) : 400

        let outURL = URL(fileURLWithPath: outPath)
        try? FileManager.default.createDirectory(
            at: outURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )

        guard let rep1x = renderBitmap(width: width, height: height, scale: 1),
              let rep2x = renderBitmap(width: width, height: height, scale: 2) else {
            FileHandle.standardError.write(Data("failed to render DMG background\n".utf8))
            exit(1)
        }

        let data: Data?
        if outURL.pathExtension.lowercased() == "png" {
            data = rep1x.representation(using: .png, properties: [:])
        } else {
            data = NSBitmapImageRep.representationOfImageReps(
                in: [rep1x, rep2x],
                using: .tiff,
                properties: [.compressionMethod: NSBitmapImageRep.TIFFCompression.lzw.rawValue]
            )
        }

        guard let output = data else {
            FileHandle.standardError.write(Data("failed to encode DMG background\n".utf8))
            exit(1)
        }

        do {
            try output.write(to: outURL)
        } catch {
            FileHandle.standardError.write(Data("failed to write \(outPath): \(error)\n".utf8))
            exit(1)
        }
    }
}
