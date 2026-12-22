import CryptoKit
import SwiftUI
import UniformTypeIdentifiers

@main
struct ExtractorApp: App {
    var body: some Scene { WindowGroup { ContentView() } }
}

struct ContentView: View {
    @State private var picking = false
    @State private var busy = false
    @State private var fraction = 0.0
    @State private var status = "Выбери ISO. Нужно около 8 ГБ свободного места."

    var body: some View {
        VStack(spacing: 20) {
            Text(status).multilineTextAlignment(.center).textSelection(.enabled)
            if busy { ProgressView(value: fraction) }
            Button("Выбрать ISO") { picking = true }
                .buttonStyle(.borderedProminent)
                .disabled(busy)
        }
        .padding()
        .fileImporter(isPresented: $picking, allowedContentTypes: [.data]) { result in
            if case .success(let url) = result { start(url) }
        }
    }

    private func start(_ url: URL) {
        busy = true
        fraction = 0
        status = "Читаю диск…"
        UIApplication.shared.isIdleTimerDisabled = true
        Task.detached(priority: .userInitiated) {
            let message: String
            let scoped = url.startAccessingSecurityScopedResource()
            do {
                let disc = try Disc(url: url)
                let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
                let game = documents.appendingPathComponent("game")
                var shown = -1
                try disc.extract(to: game) { done, total in
                    let percent = Int(done * 100 / max(total, 1))
                    if percent != shown {
                        shown = percent
                        Task { @MainActor in
                            fraction = Double(percent) / 100
                            status = "Распаковка \(percent)%. Не сворачивай приложение."
                        }
                    }
                }
                let xex = try Data(contentsOf: game.appendingPathComponent("default.xex"), options: .mappedIfSafe)
                let hash = SHA256.hash(data: xex).map { String(format: "%02x", $0) }.joined()
                message = "Готово. Файлы: «Файлы» → На iPhone → XEX Extractor → game.\n\ndefault.xex, SHA-256:\n\(hash)"
            } catch {
                message = "Ошибка: \(error.localizedDescription)"
            }
            if scoped { url.stopAccessingSecurityScopedResource() }
            await MainActor.run {
                status = message
                busy = false
                UIApplication.shared.isIdleTimerDisabled = false
            }
        }
    }
}
