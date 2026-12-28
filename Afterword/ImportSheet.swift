import SwiftUI

/// The plus button: how to bring in recordings from Voice Memos, or pick files.
struct ImportSheet: View {
    var chooseFiles: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var couldntOpen = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text("Bring in recordings").font(Theme.Fonts.title)
                VStack(alignment: .leading, spacing: 18) {
                    Text("From Voice Memos").font(.headline)
                    HStack(alignment: .top, spacing: 4) {
                        step("waveform", "Pick memos")
                        arrow
                        step("square.and.arrow.up", "Tap Share")
                        arrow
                        step("bookmark", "Afterword")
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Pick memos, tap Share, then choose Afterword")
                    Button("Open Voice Memos", action: openVoiceMemos).buttonStyle(PrimaryButtonStyle())
                    if couldntOpen {
                        Text("Open Voice Memos from your Home Screen.").font(.footnote).foregroundStyle(.secondary)
                    }
                }
                .padding(18)
                .background(Theme.card, in: RoundedRectangle(cornerRadius: 26, style: .continuous))
                Button { dismiss(); chooseFiles() } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "folder").foregroundStyle(Theme.accent)
                        Text("Choose from Files")
                        Spacer()
                        Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(Theme.ink3)
                    }
                    .padding(18)
                    .background(Theme.card, in: RoundedRectangle(cornerRadius: 26, style: .continuous))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, Theme.Space.margin).padding(.top, 28).padding(.bottom, 16)
        }
        .scrollBounceBehavior(.basedOnSize)
        .afterwordStyle()
        .background(Theme.canvas)
        .presentationDetents([.height(390), .large])
        .presentationDragIndicator(.visible)
    }

    private var arrow: some View {
        Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(Theme.ink3).padding(.top, 21)
    }

    private func step(_ symbol: String, _ title: String) -> some View {
        VStack(spacing: 8) {
            Image(systemName: symbol).font(.system(size: 21, weight: .medium)).foregroundStyle(Theme.accent)
                .frame(width: 54, height: 54).background(Theme.canvas, in: Circle())
            Text(title).font(.footnote.weight(.medium)).multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
    }

    private func openVoiceMemos() {
        guard let url = URL(string: "voicememos://") else { return }
        UIApplication.shared.open(url) { opened in if opened { dismiss() } else { withAnimation { couldntOpen = true } } }
    }
}
