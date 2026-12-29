import AVFoundation
import EditDayInboxKit
import SwiftUI
import VisionKit

/// Lets the phone in, once: the QR code from the server, or its line typed or pasted.
struct PhoneConnectView: View {
    let model: PhoneModel
    @State private var scanning = false
    @State private var line = ""
    @State private var code = ""
    @State private var name = UIDevice.current.name
    @State private var invitation: InboxInvitation?
    @State private var problem: String?
    @State private var byHand = false

    var body: some View {
        Form {
            Section {
                Text("On the server, run “editday-inbox pair phone”. It shows a QR code that works once, for ten minutes.")
                if DataScannerViewController.isSupported {
                    Button { scan() } label: { Label("Scan QR Code", systemImage: "qrcode.viewfinder").frame(maxWidth: .infinity).padding(.vertical, 4) }
                        .buttonStyle(.borderedProminent).listRowInsets(EdgeInsets()).listRowBackground(Color.clear)
                }
            }
            if let text = problem ?? model.problem?.message { Section { Label(text, systemImage: "exclamationmark.triangle").foregroundStyle(.orange) } }
            Section {
                DisclosureGroup("Type It Instead", isExpanded: $byHand) {
                    TextField("Address or the whole line", text: $line).keyboardType(.URL)
                    if InboxInvitation(line) == nil { TextField("Code, XXXXX-XXXXX", text: $code).font(.body.monospaced()) }
                    Button("Connect") { typed() }.disabled(line.isEmpty || InboxInvitation(line) == nil && code.isEmpty)
                }
                .textInputAutocapitalization(.never).autocorrectionDisabled()
            }
            Section { LabeledContent("Phone’s Name") { TextField("iPhone", text: $name).multilineTextAlignment(.trailing) } } footer: {
                Text("How this phone appears in the list of devices. Tailscale has to be on, on this phone and on the server.")
            }
            if !model.new.isEmpty { Text("\(model.new.count) shared files wait here until you are connected.").foregroundStyle(.secondary) }
        }
        .disabled(model.connecting)
        .overlay { if model.connecting { ProgressView("Connecting").padding(24).background(.regularMaterial, in: .rect(cornerRadius: 12)) } }
        .navigationTitle("Connect to EditDay")
        .onAppear { if !DataScannerViewController.isSupported { byHand = true } }
        .fullScreenCover(isPresented: $scanning) {
            NavigationStack {
                CodeScanner { text in
                    // Any other QR code in view is passed over.
                    guard let found = InboxInvitation(text) else { return }
                    scanning = false
                    confirm(found)
                }
                .ignoresSafeArea()
                .navigationTitle("Scan the Code").navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { scanning = false } } }
            }
        }
        // Whoever makes the code gets the videos, so the owner sees whose server it is first.
        .alert("Connect to \(invitation?.address.host() ?? "")?", isPresented: Binding(get: { invitation != nil }, set: { if !$0 { invitation = nil } }),
               presenting: invitation) { found in
            Button("Connect") { model.connect(found.address, code: found.code, name: name) }
            Button("Cancel", role: .cancel) {}
        } message: { _ in Text("Everything you send from this phone goes there. Go on only if this is your own server.") }
    }

    private func scan() {
        problem = nil
        Task {
            if await AVCaptureDevice.requestAccess(for: .video) { scanning = true } else {
                problem = "EditDay may not use the camera. Allow it in Settings, or type the line instead."
                byHand = true
            }
        }
    }

    private func typed() {
        problem = nil
        if let found = InboxInvitation(line) { return confirm(found) }
        do throws(InboxError) {
            let address = try InboxAddress.parse(line)
            let clean = code.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
            guard let found = InboxInvitation("EditDay phone \(address.absoluteString) \(clean)") else { throw .wrongCode }
            confirm(found)
        } catch { problem = error.message }
    }

    private func confirm(_ found: InboxInvitation) {
        guard found.role == "phone" else { problem = "This code is for a Mac. Run “editday-inbox pair phone”."; return }
        invitation = found
    }
}

private struct CodeScanner: UIViewControllerRepresentable {
    let found: (String) -> Void

    func makeUIViewController(context: Context) -> DataScannerViewController {
        let scanner = DataScannerViewController(recognizedDataTypes: [.barcode(symbologies: [.qr])], isHighlightingEnabled: true)
        scanner.delegate = context.coordinator
        return scanner
    }

    func updateUIViewController(_ scanner: DataScannerViewController, context: Context) { if !scanner.isScanning { try? scanner.startScanning() } }
    static func dismantleUIViewController(_ scanner: DataScannerViewController, coordinator: Coordinator) { scanner.stopScanning() }
    func makeCoordinator() -> Coordinator { Coordinator(found: found) }

    @MainActor final class Coordinator: NSObject, DataScannerViewControllerDelegate {
        let found: (String) -> Void
        init(found: @escaping (String) -> Void) { self.found = found }

        func dataScanner(_ dataScanner: DataScannerViewController, didAdd addedItems: [RecognizedItem], allItems: [RecognizedItem]) {
            for case .barcode(let code) in addedItems { if let text = code.payloadStringValue { found(text) } }
        }
    }
}
