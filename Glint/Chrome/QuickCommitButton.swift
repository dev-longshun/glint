import AppKit
import SwiftUI

struct QuickCommitResultView: View {
    let result: QuickCommitResult
    let close: () -> Void

    private var tint: Color {
        switch result.status {
        case .ok: return Theme.green
        case .skip: return Theme.orange
        case .failed: return .red
        }
    }

    private var headline: LocalizedStringKey {
        switch result.status {
        case .ok: return result.pushed ? "Committed and pushed" : "Committed"
        case .skip: return "Nothing committed"
        case .failed: return "Commit failed"
        }
    }

    private var meta: String {
        let provider = result.provider == "subscription" ? String(localized: "Claude subscription") : result.provider
        let seconds = String(format: "%.1fs", Double(result.elapsedMs) / 1000)
        return "\(QuickCommitPreferences.modelLabel(result.model)) · \(provider) · \(seconds)"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 7) {
                Image(systemName: result.status == .ok ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                    .foregroundStyle(tint)
                Text(headline).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(Theme.text1)
                Spacer(minLength: 8)
                Text(verbatim: meta).font(.system(size: 10.5)).foregroundStyle(Theme.text4)
                    .lineLimit(1).truncationMode(.middle)
            }
            if result.status == .ok, let hash = result.hash {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(verbatim: hash)
                        .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                        .foregroundStyle(Theme.text3)
                    Text(verbatim: result.title ?? "")
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.text1)
                        .lineLimit(3)
                        .textSelection(.enabled)
                }
            } else {
                ScrollView {
                    Text(verbatim: result.detail)
                        .font(.system(size: 11.5))
                        .foregroundStyle(Theme.text2)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 120)
                HStack {
                    Spacer()
                    Button("Copy") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(result.detail, forType: .string)
                    }
                    Button("Close", action: close).keyboardShortcut(.cancelAction)
                }
                .controlSize(.small)
            }
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 7).fill(Theme.overlay(0.04)))
    }
}
