import SwiftUI

struct SettingsView: View {
    @EnvironmentObject private var library: LibraryStore
    @Environment(\.dismiss) private var dismiss
    @AppStorage(TranscriptionBackend.storageKey) private var backend = TranscriptionBackend.appleOnDevice.rawValue
    @AppStorage(HostedTranscriber.Configuration.baseURLKey) private var baseURL = HostedTranscriber.Configuration.defaultBaseURL
    @AppStorage(HostedTranscriber.Configuration.modelKey) private var hostedModel = HostedTranscriber.Configuration.defaultModel
    @AppStorage(HostedTranscriber.Configuration.consentKey) private var consent = false
    @State private var apiKey = ""
    @State private var keySaved = HostedAPIKey.load() != nil

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Transcription", selection: $backend) {
                        ForEach(TranscriptionBackend.allCases) { Text($0.title).tag($0.rawValue) }
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                } header: {
                    Text("Transcription")
                } footer: {
                    Text("Every backend gets the same pipeline: silence is trimmed, audio is split at pauses, and each segment is measured for pace, pauses, speaking time, loudness and pitch. Only the speech recognizer differs.")
                }
                .disabled(library.processing)

                WhisperModelSection(store: library.whisperModel)

                Section {
                    Toggle("Allow uploading speech segments", isOn: $consent)
                    TextField("API base URL", text: $baseURL)
                        .textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL)
                    TextField("Model", text: $hostedModel)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                    SecureField(keySaved ? "API key saved · enter to replace" : "API key", text: $apiKey)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                    HStack {
                        Button("Save key") { keySaved = HostedAPIKey.save(apiKey) && !apiKey.isEmpty; apiKey = "" }
                            .disabled(apiKey.isEmpty)
                        Spacer()
                        Button("Remove key", role: .destructive) { HostedAPIKey.save(""); keySaved = false }
                            .disabled(!keySaved)
                    }.buttonStyle(.borderless)
                } header: {
                    Text("Hosted Whisper API (optional)")
                } footer: {
                    Text("Off by default. When chosen and allowed, each speech segment is sent as audio to \(URL(string: baseURL)?.host ?? "the service") under that provider's terms; the analysis still runs on this phone. Works with OpenAI-compatible /audio/transcriptions endpoints. The key is kept in this device's Keychain.")
                }
                .disabled(library.processing)
            }
            .navigationTitle("Settings")
            .toolbar { Button("Done") { dismiss() } }
        }
    }
}

private struct WhisperModelSection: View {
    @ObservedObject var store: WhisperModelStore

    var body: some View {
        Section {
            if store.installed {
                Label("Installed", systemImage: "checkmark.circle")
                Button("Delete model", role: .destructive) { store.delete() }
            } else if store.downloading {
                ProgressView(value: store.progress) {
                    Text("Downloading \(Int(store.progress * 100))%")
                }
                Button("Cancel download") { store.cancel() }
            } else {
                Button("Download model (\(ByteCountFormatter.string(fromByteCount: WhisperModelStore.totalBytes, countStyle: .file)))") {
                    store.download()
                }
            }
            if let error = store.error { Text(error).foregroundStyle(.red) }
        } header: {
            Text("Whisper small.en model")
        } footer: {
            Text("Runs entirely on this phone through sherpa-onnx (int8 weights). Download over Wi-Fi; files are checksum-verified and excluded from backups. Slower than Apple Speech on older phones but adds punctuation and handles long pauses well.")
        }
    }
}
