import Testing
import CoreImage
import CoreImage.CIFilterBuiltins
import Vision
@testable import Typo

/// Tells apart "Vision can't detect barcodes here" from "our rendering doesn't scan".
@Suite("Scan diagnostics")
struct ScanDiagnosticsTests {
    private func plainQR(_ text: String) -> CGImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let out = filter.outputImage?.transformed(by: CGAffineTransform(scaleX: 12, y: 12)) else { return nil }
        return CIContext().createCGImage(out, from: out.extent)
    }

    @Test func visionOnPlainCoreImageQR() async throws {
        let image = try #require(plainQR("https://example.com"))
        do {
            let found = try await DetectBarcodesRequest().perform(on: image, orientation: nil)
            print("DIAG vision plain: \(found.count) found, payloads \(found.compactMap(\.payloadString))")
        } catch {
            print("DIAG vision plain threw: \(error)")
        }
        let detector = CIDetector(ofType: CIDetectorTypeQRCode, context: nil, options: nil)
        let features = detector?.features(in: CIImage(cgImage: image)) ?? []
        print("DIAG CIDetector plain: \(features.compactMap { ($0 as? CIQRCodeFeature)?.messageString })")
    }

    @MainActor
    @Test func visionOnRenderedClassicQR() async throws {
        let style = CodeStyle.presets[0].style
        let matrix = try CodeGenerator.matrix(for: "https://example.com", symbology: .qr, correction: style.correction)
        let image = try #require(CodeExporter.cgImage(matrix: matrix, symbology: .qr, style: style))
        print("DIAG rendered size \(image.width)x\(image.height) bpc \(image.bitsPerComponent) alpha \(image.alphaInfo.rawValue)")
        do {
            let found = try await DetectBarcodesRequest().perform(on: image, orientation: nil)
            print("DIAG vision rendered: \(found.count) found, payloads \(found.compactMap(\.payloadString))")
        } catch {
            print("DIAG vision rendered threw: \(error)")
        }
        let detector = CIDetector(ofType: CIDetectorTypeQRCode, context: nil, options: nil)
        let features = detector?.features(in: CIImage(cgImage: image)) ?? []
        print("DIAG CIDetector rendered: \(features.compactMap { ($0 as? CIQRCodeFeature)?.messageString })")
    }
}
