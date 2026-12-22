import SwiftUI

struct SpeechChangeNotice: View {
    let engines: [SpeechEngineKind]
    let needsModel: Bool
    var missingVoices: [String] = []
    let finish: (Bool) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("OpenAI speech is no longer available").font(.headline)
            if engines.isEmpty {
                Text("Narrateify will use the voices in Settings → Reading.")
            } else {
                Text("Your reading list now includes local voices from "
                     + engines.map(\.shortName).joined(separator: " and ") + ".")
            }
            Text("Change voices in Settings → Reading. You can still use OpenAI for translation.")
            if !missingVoices.isEmpty {
                Text("Install a voice for " + missingVoices.joined(separator: ", ")
                     + " in System Settings → Accessibility, or choose another engine in Reading.")
            }
            if needsModel {
                Text("Some languages need Supertonic. Download it for free now or later in Settings → Engines.")
            }
            HStack {
                Spacer()
                if needsModel {
                    Button("Later") { finish(false) }.keyboardShortcut(.cancelAction)
                    Button("Download Supertonic") { finish(true) }
                } else {
                    Button("OK") { finish(false) }.keyboardShortcut(.defaultAction)
                }
            }
        }
        .padding(22)
        .frame(width: 390)
        .fixedSize(horizontal: false, vertical: true)
    }
}
