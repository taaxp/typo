import CoreImage
import CoreImage.CIFilterBuiltins
import Vision
@testable import Typo

/// Vision finds no barcodes in the iOS Simulator (it returns nothing even for a plain
/// Core Image QR code), so tests check QR codes with Vision on devices and fall back to
/// Core Image's QR reader where Vision can't read a known-good reference code.
enum QRReadback {
    static func scans(_ image: CGImage, expecting message: String) async -> Bool {
        if await visionWorks() {
            return await ScanCheck.verify(image, expecting: message) == .scans
        }
        let detector = CIDetector(ofType: CIDetectorTypeQRCode, context: nil,
                                  options: [CIDetectorAccuracy: CIDetectorAccuracyHigh])
        let features = detector?.features(in: CIImage(cgImage: image)) ?? []
        return features.contains { ($0 as? CIQRCodeFeature)?.messageString == message }
    }

    private static func visionWorks() async -> Bool {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data("https://example.com".utf8)
        guard let out = filter.outputImage?.transformed(by: CGAffineTransform(scaleX: 12, y: 12)),
              let reference = CIContext().createCGImage(out, from: out.extent) else { return false }
        return await ScanCheck.verify(reference, expecting: "https://example.com") == .scans
    }
}
