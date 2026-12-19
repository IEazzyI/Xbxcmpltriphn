import SwiftUI
import UniformTypeIdentifiers

@main struct XboxForge: App {
    var body: some Scene { WindowGroup { ContentView() } }
}
struct ContentView: View {
    @State private var importing = false
    @State private var report = "Выберите файл игры Xbox 360"
    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    Text("Xbox 360 → iOS").font(.largeTitle.bold())
                    Text("Экспериментальный AOT-компилятор").foregroundStyle(.secondary)
                    Button("Импорт игры") { importing = true }.buttonStyle(.borderedProminent)
                    Text(report).font(.system(.body, design: .monospaced)).textSelection(.enabled)
                    Label("Перекомпиляция ARM64: не реализована", systemImage: "cpu")
                    Label("Экспорт игрового IPA: недоступен", systemImage: "archivebox")
                }.frame(maxWidth: .infinity, alignment: .leading).padding()
            }.navigationTitle("XboxForge")
        }.fileImporter(isPresented: $importing, allowedContentTypes: [.item]) { result in
            do {
                let url = try result.get()
                let access = url.startAccessingSecurityScopedResource()
                defer { if access { url.stopAccessingSecurityScopedResource() } }
                let file = try FileHandle(forReadingFrom: url)
                defer { try? file.close() }
                let data = try file.read(upToCount: 24) ?? Data()
                report = url.lastPathComponent + "\n" + XEXInspector.inspect(data)
            } catch { report = error.localizedDescription }
        }
    }
}
enum XEXInspector {
    static func inspect(_ data: Data) -> String {
        let b = Array(data)
        guard b.count >= 24 else { return "Недостаточно данных" }
        guard Array(b.prefix(4)) == [0x58,0x45,0x58,0x32] else { return "Не XEX2. ISO/GOD пока не поддерживаются." }
        func u32(_ i: Int) -> UInt32 {
            b[i..<i+4].reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
        }
        return "XEX2\nFlags: \(String(u32(4), radix: 16))\nPE offset: \(u32(8))\nSecurity offset: \(u32(16))\nOptional headers: \(u32(20))"
    }
}
