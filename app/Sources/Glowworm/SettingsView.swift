import SwiftUI

struct SettingsView: View {
    @ObservedObject var model: GlowwormModel
    @ObservedObject var narrator: Narrator

    var body: some View {
        Form {
            Section("Voice") {
                Picker("Model", selection: $narrator.model) {
                    ForEach(VoiceModel.allCases, id: \.self) { choice in
                        // One text: each text in a radio group gets its own button.
                        (Text(choice.name) + Text("\n\(choice.detail)").font(.callout).foregroundStyle(.secondary))
                            .padding(.bottom, 4)
                            .tag(choice)
                    }
                }
                .pickerStyle(.radioGroup)
                if model.isLoadingVoices {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("Loading \(narrator.model.name)…\(narrator.model == .pocket ? " The first time, it is downloaded." : "")")
                    }
                    .foregroundStyle(.secondary)
                } else if let problem = model.voiceProblem {
                    Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                }
                Picker("Voice", selection: $narrator.voice) {
                    ForEach(model.voices.isEmpty ? [narrator.voice] : model.voices, id: \.self) {
                        Text(narrator.model.voiceName($0)).tag($0)
                    }
                }
                .disabled(model.voices.isEmpty)
            }
            Section("Numbers and symbols (Pocket TTS only)") {
                Toggle(isOn: $narrator.spellsOut) {
                    Text("Spell out with Qwen")
                    Text(
                        "Reads “7.4 V” as “seven point four volts”. Uses more than 1 GB of memory. "
                            + "Without it, Pocket TTS can stop in the middle of a sentence with a number.")
                }
                .disabled(narrator.model != .pocket)
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        .background(Desk.top.swiftUI)
        .toolbarBackground(Desk.header.swiftUI, for: .windowToolbar)
        .toolbarBackground(.visible, for: .windowToolbar)
        .tint(Desk.lamp.swiftUI)
        .preferredColorScheme(.dark)
        .frame(width: 460)
        .fixedSize(horizontal: false, vertical: true)
    }
}
