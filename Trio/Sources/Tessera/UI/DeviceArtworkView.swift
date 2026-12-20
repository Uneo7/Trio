import SwiftUI
import TesseraKit
import UIKit

/// Draws the picture a registry entry carries. It knows no device: the
/// bytes and the format come from the registry, for an identifier the app
/// already holds.
struct DeviceArtworkView: View {
    let artwork: DeviceArtwork
    var height: CGFloat = 90

    var body: some View {
        if let image = UIImage(artwork: artwork, height: height) {
            Image(uiImage: image)
                .resizable()
                .scaledToFit()
                .frame(height: height)
                .accessibilityHidden(true)
        }
    }
}

extension UIImage {
    /// `height` is used by a vector drawing only, which has no pixels of its
    /// own.
    convenience init?(artwork: DeviceArtwork, height: CGFloat) {
        switch artwork.format {
        case .png,
             .jpeg:
            self.init(data: artwork.data)
        case .pdf:
            guard let page = Self.firstPage(of: artwork.data) else { return nil }
            let box = page.getBoxRect(.cropBox)
            guard box.width > 0, box.height > 0 else { return nil }
            let size = CGSize(width: box.width * height / box.height, height: height)
            let image = UIGraphicsImageRenderer(size: size).image { context in
                context.cgContext.translateBy(x: 0, y: size.height)
                context.cgContext.scaleBy(x: size.width / box.width, y: -size.height / box.height)
                context.cgContext.translateBy(x: -box.origin.x, y: -box.origin.y)
                context.cgContext.drawPDFPage(page)
            }
            guard let cgImage = image.cgImage else { return nil }
            self.init(cgImage: cgImage, scale: image.scale, orientation: .up)
        }
    }

    private static func firstPage(of data: Data) -> CGPDFPage? {
        guard let provider = CGDataProvider(data: data as CFData),
              let document = CGPDFDocument(provider)
        else { return nil }
        return document.page(at: 1)
    }
}
