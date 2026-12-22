import CryptoKit
import SwiftUI

@main
struct ExtractorApp: App {
    var body: some Scene { WindowGroup { ContentView() } }
}

struct ContentView: View {
    @Environment(\.scenePhase) private var phase
    @State private var iso: URL?
    @State private var busy = false
    @State private var fraction = 0.0
    @State private var status = ""

    var body: some View {
        VStack(spacing: 20) {
            Text(status).multilineTextAlignment(.center).textSelection(.enabled)
            if busy { ProgressView(value: fraction) }
            Button("Распаковать") { if let iso { start(iso) } }
                .buttonStyle(.borderedProminent)
                .disabled(busy || iso == nil)
            Button("Обновить") { scan() }
                .disabled(busy)
        }
        .padding()
        .onAppear { scan() }
        .onChange(of: phase) { _, new in if new == .active && !busy { scan() } }
    }

    private var documents: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }

    // No file picker: the ISO is moved into this app's own folder with the Files app.
    private func scan() {
        let manager = FileManager.default
        // Files shows the app's folder only when it is not empty.
        let note = documents.appendingPathComponent("Положи ISO сюда.txt")
        if !manager.fileExists(atPath: note.path) { try? Data().write(to: note) }
        let items = (try? manager.contentsOfDirectory(at: documents, includingPropertiesForKeys: nil)) ?? []
        iso = items.first { $0.pathExtension.lowercased() == "iso" }
        if let iso {
            status = "Найден: \(iso.lastPathComponent)\nНужно ещё около 8 ГБ свободного места."
        } else if !status.hasPrefix("Готово") {
            status = "ISO не найден.\nВ «Файлах» перемести его в: На iPhone → XEX Extractor."
        }
    }

    private func start(_ url: URL) {
        busy = true
        fraction = 0
        status = "Читаю диск…"
        UIApplication.shared.isIdleTimerDisabled = true
        Task.detached(priority: .userInitiated) {
            let message: String
            do {
                let disc = try Disc(url: url)
                let game = url.deletingLastPathComponent().appendingPathComponent("game")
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
            await MainActor.run {
                status = message
                busy = false
                UIApplication.shared.isIdleTimerDisabled = false
            }
        }
    }
}
