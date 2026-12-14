#if os(iOS)
import SwiftUI
import VisionKit

/// Reads a card's number, expiry and name with the camera. Security codes are
/// ignored. Nothing is saved until the user confirms in `CardEditor`.
struct CardScannerView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var found: (number: String?, expiry: String?, name: String?)?
    @State private var confirming = false
    /// Set once a number is read. Recognition stops so the confirmation sheet can't
    /// be presented again while it is up or closing (this screen closes with it).
    @State private var captured = false
    /// nil until camera permission has been checked (and asked for the first time).
    @State private var cameraAllowed: Bool?
    @State private var scanFailed = false

    /// The live scanner can run: supported hardware, camera access on, and it started.
    private var cameraReady: Bool {
        DataScannerViewController.isSupported && cameraAllowed == true
            && DataScannerViewController.isAvailable && !scanFailed
    }

    var body: some View {
        ZStack {
            if !DataScannerViewController.isSupported {
                ContentUnavailableView("Scanning isn't supported on this device", systemImage: "camera.metering.unknown")
            } else if cameraReady {
                CardTextScanner(paused: captured, onLines: { lines in
                    guard !captured else { return }
                    let result = CardNumber.extract(fromLines: lines)
                    if result.number != nil {
                        found = result
                        captured = true
                        confirming = true
                    }
                }, onError: { _ in scanFailed = true })
                .ignoresSafeArea()
            } else if cameraAllowed != nil {
                CameraUnavailableView(failedToStart: scanFailed)
            }
            if cameraReady {
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .strokeBorder(.white.opacity(0.9), lineWidth: 3)
                    .aspectRatio(1.586, contentMode: .fit)   // ISO/IEC 7810 ID-1 card shape
                    .padding(28)
                    .allowsHitTesting(false)
            }
        }
        // Keep full-screen size while the permission check runs or the fallback shows.
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task {
            guard DataScannerViewController.isSupported else { return }
            cameraAllowed = await CameraAccess.isAllowed()
        }
        .overlay(alignment: .top) {
            HStack {
                Button { dismiss() } label: { Image(systemName: "xmark").font(.headline).frame(width: 44, height: 44) }
                    .buttonStyle(.plain).glassEffect(.regular.interactive(), in: Circle())
                    .accessibilityLabel("Close")
                Spacer()
            }
            .padding(16)
        }
        .overlay(alignment: .bottom) {
            if cameraReady {
                Label("Hold the front of the card inside the frame. Typo ignores the security code.", systemImage: "creditcard.viewfinder")
                    .font(.footnote.weight(.medium))
                    .padding(.horizontal, 16).padding(.vertical, 12)
                    .glassEffect()
                    .padding(24)
            }
        }
        .sheet(isPresented: $confirming, onDismiss: { dismiss() }) {
            NavigationStack { CardEditor(card: nil, prefill: found) }
        }
    }
}

private struct CardTextScanner: UIViewControllerRepresentable {
    /// Stops recognition (and ignores late results) while a read number is being confirmed.
    let paused: Bool
    let onLines: ([String]) -> Void
    /// Called when scanning can't start or stops being available (for example, camera access is turned off).
    let onError: (Error) -> Void

    func makeUIViewController(context: Context) -> DataScannerViewController {
        let controller = DataScannerViewController(
            recognizedDataTypes: [.text()],
            qualityLevel: .accurate,
            recognizesMultipleItems: true,
            isHighFrameRateTrackingEnabled: false,
            isPinchToZoomEnabled: false,
            isGuidanceEnabled: false,
            isHighlightingEnabled: false)
        controller.delegate = context.coordinator
        let coordinator = context.coordinator
        coordinator.paused = paused
        DispatchQueue.main.async {
            guard !coordinator.paused, !controller.isScanning else { return }
            do { try controller.startScanning() } catch { onError(error) }
        }
        return controller
    }

    func updateUIViewController(_ controller: DataScannerViewController, context: Context) {
        context.coordinator.paused = paused
        // Once a number is captured this screen closes after confirmation, so there is no restart.
        if paused && controller.isScanning { controller.stopScanning() }
    }

    static func dismantleUIViewController(_ controller: DataScannerViewController, coordinator: Coordinator) {
        controller.stopScanning()
    }

    func makeCoordinator() -> Coordinator { Coordinator(onLines: onLines, onError: onError) }

    final class Coordinator: NSObject, DataScannerViewControllerDelegate {
        let onLines: ([String]) -> Void
        let onError: (Error) -> Void
        var paused = false
        init(onLines: @escaping ([String]) -> Void, onError: @escaping (Error) -> Void) {
            self.onLines = onLines
            self.onError = onError
        }

        func dataScanner(_ dataScanner: DataScannerViewController, becameUnavailableWithError error: DataScannerViewController.ScanningUnavailable) {
            onError(error)
        }

        func dataScanner(_ dataScanner: DataScannerViewController, didAdd addedItems: [RecognizedItem], allItems: [RecognizedItem]) {
            report(allItems)
        }

        func dataScanner(_ dataScanner: DataScannerViewController, didUpdate updatedItems: [RecognizedItem], allItems: [RecognizedItem]) {
            report(allItems)
        }

        private func report(_ items: [RecognizedItem]) {
            guard !paused else { return }
            let lines: [String] = items.compactMap {
                if case .text(let text) = $0 { return text.transcript }
                return nil
            }
            onLines(lines)
        }
    }
}
#endif
