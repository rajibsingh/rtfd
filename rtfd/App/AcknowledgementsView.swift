import SwiftUI

/// Displays open-source license attributions bundled inside `Renderer.bundle/LICENSES.md`.
struct AcknowledgementsView: View {
    private let licenseText: String

    init() {
        if let bundleURL = Bundle.main.url(forResource: "Renderer", withExtension: "bundle"),
           let text = try? String(contentsOf: bundleURL.appendingPathComponent("LICENSES.md"), encoding: .utf8)
        {
            self.licenseText = text
        } else {
            self.licenseText = "Open-source license file could not be loaded."
        }
    }

    var body: some View {
        ScrollView {
            Text(licenseText)
                .font(.system(.callout, design: .monospaced))
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(20)
        }
        .frame(minWidth: 520, minHeight: 420)
    }
}
