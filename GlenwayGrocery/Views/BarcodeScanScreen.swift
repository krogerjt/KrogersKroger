import SwiftUI
import VisionKit

/// Scan an empty box at home to put that exact product back on the list.
struct BarcodeScanScreen: View {
    let onCode: (String) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Group {
                if DataScannerViewController.isSupported && DataScannerViewController.isAvailable {
                    ScannerView(onCode: onCode).ignoresSafeArea()
                } else {
                    ContentUnavailableView("Scanner unavailable", systemImage: "barcode",
                                           description: Text("This device can't scan barcodes, or camera access is off."))
                }
            }
            .navigationTitle("Scan a barcode")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } } }
        }
    }
}

private struct ScannerView: UIViewControllerRepresentable {
    let onCode: (String) -> Void

    func makeUIViewController(context: Context) -> DataScannerViewController {
        let vc = DataScannerViewController(recognizedDataTypes: [.barcode()], qualityLevel: .balanced,
                                           isHighlightingEnabled: true)
        vc.delegate = context.coordinator
        try? vc.startScanning()
        return vc
    }

    func updateUIViewController(_ vc: DataScannerViewController, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(onCode: onCode) }

    final class Coordinator: NSObject, DataScannerViewControllerDelegate {
        let onCode: (String) -> Void
        private var done = false
        init(onCode: @escaping (String) -> Void) { self.onCode = onCode }

        func dataScanner(_ scanner: DataScannerViewController, didAdd items: [RecognizedItem], allItems: [RecognizedItem]) {
            guard !done else { return }
            for item in items {
                if case .barcode(let code) = item, let value = code.payloadStringValue {
                    done = true
                    scanner.stopScanning()
                    onCode(value)
                    return
                }
            }
        }
    }
}

extension GroceryStore {
    /// Kroger product IDs are usually the 13-digit UPC without the check digit; try that, then a search.
    func addScanned(code: String) async {
        guard let loc = AppSettings.currentLocationId else { return }
        let digits = code.filter(\.isNumber)
        var candidates: [String] = []
        if digits.count >= 12 { candidates.append(String(String(digits.dropLast()).suffix(13)).leftPad(to: 13)) }
        candidates.append(digits.leftPad(to: 13))
        for id in candidates {
            if let p = try? await KrogerClient.shared.product(id: id, locationId: loc) {
                add(name: p.name, product: p); return
            }
        }
        if let p = try? await KrogerClient.shared.searchProducts(digits, locationId: loc, limit: 1).first {
            add(name: p.name, product: p)
        }
    }
}

private extension String {
    func leftPad(to n: Int) -> String { count >= n ? self : String(repeating: "0", count: n - count) + self }
}
