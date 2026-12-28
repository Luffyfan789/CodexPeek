import AppKit

// Render the checked-in vector directly. A Quick Look thumbnail can add an
// opaque white backdrop and leave a square border around the Finder icon.
@MainActor
func renderIcon(input: URL, output: URL) throws {
    let side = 1024
    guard let image = NSImage(contentsOf: input),
          let bitmap = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
          ),
          let context = NSGraphicsContext(bitmapImageRep: bitmap) else {
        throw CocoaError(.fileReadCorruptFile)
    }
    let bounds = NSRect(x: 0, y: 0, width: side, height: side)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = context
    context.imageInterpolation = .high
    context.cgContext.clear(bounds)
    image.draw(in: bounds, from: .zero, operation: .sourceOver, fraction: 1)
    context.cgContext.flush()
    NSGraphicsContext.restoreGraphicsState()

    guard let edge = bitmap.colorAt(x: 0, y: 0), edge.alphaComponent < 0.01,
          let center = bitmap.colorAt(x: side / 2, y: side / 2), center.alphaComponent > 0.99,
          let data = bitmap.representation(using: .png, properties: [:]) else {
        throw CocoaError(.fileReadCorruptFile)
    }
    try data.write(to: output, options: .atomic)
}

guard CommandLine.arguments.count == 3 else {
    print("Usage: swift Scripts/render_icon.swift AppLogo.svg Output.png")
    exit(2)
}
do {
    try MainActor.assumeIsolated {
        try renderIcon(input: URL(fileURLWithPath: CommandLine.arguments[1]),
                       output: URL(fileURLWithPath: CommandLine.arguments[2]))
    }
} catch {
    print("Could not render a transparent macOS app icon. \(error.localizedDescription)")
    exit(1)
}
