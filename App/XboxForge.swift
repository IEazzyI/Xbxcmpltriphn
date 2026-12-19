import SwiftUI
import UniformTypeIdentifiers

@main struct XboxForge: App {
    var body: some Scene { WindowGroup { ContentView() } }
}
struct ContentView: View {
    @State private var importing = false
    @State private var busy = false
    @State private var result = ForgeResult(log:"Выберите файл для анализа.")
    var body: some View {
        NavigationStack {
            List {
                Section("PowerPC → ARM64") {
                    Button { importing = true } label: {
                        Label("Выбрать ISO, XEX или PPC",systemImage:"folder")
                    }.disabled(busy)
                    if busy { ProgressView("Чтение и компиляция…") }
                    if let file = result.output {
                        ShareLink(item:file) { Label("Сохранить код ARM64",systemImage:"square.and.arrow.up") }
                    }
                    Text("Компилируется одна функция без вложенных вызовов. Запуск игр и сборка игрового IPA пока недоступны.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                Section("Журнал") {
                    Text(result.log).font(.system(.footnote,design:.monospaced)).textSelection(.enabled)
                    ShareLink(item:result.log) { Text("Поделиться журналом") }
                }
            }.navigationTitle("XboxForge").tint(.green)
        }.fileImporter(isPresented:$importing,allowedContentTypes:[.data]) { selection in
            Task { @MainActor in
                busy = true
                defer { busy = false }
                result = ForgeResult(log:"Открытие файла…")
                do {
                    let url = try selection.get()
                    result = try await Task.detached(priority:.userInitiated) {
                        try ForgeResult.build(url)
                    }.value
                } catch { result = ForgeResult(log:error.localizedDescription) }
            }
        }
    }
}
