import EditDayCore
import EditDayPipeline
import SwiftUI

/// Every voice clearer and more even: a switch, and how much. Says when the voice is still heard as recorded.
struct VoiceEnhanceControl: View {
    /// 0 to 1; nil = off.
    let amount: Double?
    let maker: VoiceModel
    var still = false
    let base: () -> EditBase
    let save: (Double?, EditBase) -> Void
    @State private var draft: Double?
    @State private var started: EditBase?
    /// Switching it off and on again to compare keeps the amount.
    @State private var last: Double?
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text("Enhance voice").font(.callout.weight(.semibold))
                Spacer(minLength: 0)
                StillSwitch(name: "", isOn: amount != nil, still: still) { save($0 ? last ?? VoiceEnhance.standard : nil, base()) }
                    .fixedSize().accessibilityLabel("Enhance voice")
            }
            .help("Less rumble and boom, clearer words, smaller jumps in level")
            if let amount {
                let shown = draft ?? amount
                InspectorSlider(title: "Amount", value: shown, range: 0.01...1, text: VoiceEnhance.text(shown), still: still, change: { value in
                    if started == nil { started = base() }
                    draft = VoiceEnhance.stored(value) ?? 0.01
                }, end: {
                    if let draft, draft != amount { save(draft, started ?? base()) } else { draft = nil }
                    started = nil
                })
                switch maker.state {
                case .ready: EmptyView()
                case .making(let done):
                    HStack(spacing: 8) {
                        Text("Preparing \(done.formatted(.percent.precision(.fractionLength(0)))). Until then you hear the voice as recorded.").fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                        Button("Cancel", action: maker.cancel).controlSize(.small)
                    }
                    .font(.caption).foregroundStyle(.secondary)
                case .failed(let why):
                    HStack(spacing: 8) {
                        Text(why).fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                        Button("Try Again", action: maker.retry).controlSize(.small)
                    }
                    .font(.caption).foregroundStyle(.secondary)
                }
            }
            Text("Clearer, more even speech, as loud as before. For the camera, microphones and voice-overs; music stays as it is.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .onChange(of: amount) { old, new in
            draft = nil
            if new == nil { last = old }
        }
        // A save that failed goes back to what is stored.
        .onChange(of: enabled) { if enabled { draft = nil } }
    }
}
