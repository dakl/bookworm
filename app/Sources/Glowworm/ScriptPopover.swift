import SwiftUI

/// What the Prepare button opens: what is sent, how far it is, and what came of it.
struct ScriptPopover: View {
    @ObservedObject var model: GlowwormModel
    @ObservedObject var maker: ScriptMaker

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Prepare with Claude").font(.headline)
            if maker.document != nil, maker.document == model.openDocument {
                ProgressView(value: Double(maker.done), total: Double(max(maker.parts, 1))) {
                    Text("Part \(min(maker.done + 1, maker.parts)) of \(maker.parts). You can listen meanwhile.")
                }
                Button("Stop") { maker.stop() }
            } else if let script = model.script {
                Text(summary(script)).foregroundStyle(.secondary)
                HStack {
                    Button("Remove Script") { model.removeScript() }
                    Button("Prepare Again") { model.prepareScript() }.disabled(maker.isWorking)
                }
            } else {
                Text(
                    "Claude writes numbers, symbols and equations as words, and leaves out citations, the "
                        + "reference list, author lists and table cells. The page does not change.")
                Text("This sends the text of the document (\(words) words) to Claude, on your account.")
                    .foregroundStyle(.secondary)
                Button("Prepare") { model.prepareScript() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(maker.isWorking)
                if maker.isWorking { Text("Another document is being prepared.").foregroundStyle(.secondary) }
            }
            if let problem = maker.problem {
                Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(width: 320, alignment: .leading)
        .padding(16)
    }

    private var words: String {
        model.narrator.sentenceList.reduce(0) { $0 + $1.text.split(separator: " ").count }.formatted()
    }

    private func summary(_ script: Script) -> String {
        let reworded = script.edits.count - script.skipped
        var text = "\(reworded.formatted()) places are said in words and \(script.skipped.formatted()) are left out."
        if script.refused > 0 { text += " \(script.refused.formatted()) changes were refused, because they touched plain text." }
        if !script.isComplete { text += " Claude did not finish the document." }
        return text
    }
}

/// The instruction that goes to Claude with every part of a document.
struct ScriptSettings: View {
    @State private var prompt = ScriptMaker.prompt

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Claude gets this with the text of a document when you press Prepare.")
            TextEditor(text: $prompt)
                .font(.system(size: 12, design: .monospaced))
                .scrollContentBackground(.hidden)
                .padding(8)
                .background(Desk.top.swiftUI, in: .rect(cornerRadius: 8))
                .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(Desk.edge.swiftUI) }
                .onChange(of: prompt) { ScriptMaker.prompt = prompt }
                .accessibilityLabel("Prompt for Claude")
            HStack(alignment: .top) {
                Text(
                    "Keep the three line formats. Glowworm refuses a change to plain words, a quote it cannot "
                        + "find, and a skip for any other reason. Changes apply the next time you press Prepare.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer()
                Button("Restore Default") { prompt = ScriptMaker.defaultPrompt }
                    .disabled(prompt == ScriptMaker.defaultPrompt)
            }
        }
        .padding(20)
        .frame(width: 620, height: 520)
    }
}
