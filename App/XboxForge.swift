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
                Section("Запуск без JIT") {
                    Button {
                        busy = true
                        result = ForgeResult(log:"Компиляция PowerPC…")
                        Task { @MainActor in
                            defer { busy = false }
                            do {
                                result = try await Task.detached {
                                    try ForgeResult.package(Cartridge.pulse,log:"Pulse • PowerPC\n")
                                }.value
                            } catch { result = ForgeResult(log:error.localizedDescription) }
                        }
                    } label: {
                        Label("Собрать игру Pulse",systemImage:"gamecontroller.fill")
                    }.disabled(busy)
                    Text("Нажимай на кнопку в зелёной зоне. Серия попаданий даёт больше очков.").font(.footnote)
                }
                Section("PowerPC → ARM64") {
                    Button { importing = true } label: {
                        Label("Выбрать ISO, XEX или PPC",systemImage:"folder")
                    }.disabled(busy)
                    if busy { ProgressView("Чтение и компиляция…") }
                    if let ipa = result.ipa {
                        ShareLink(item:ipa) { Label("Сохранить " + ipa.lastPathComponent,systemImage:"shippingbox.fill") }
                        Text("Подпиши и установи IPA отдельно.").font(.footnote)
                    }
                    if let file = result.output {
                        ShareLink(item:file) { Label("Сохранить код ARM64",systemImage:"square.and.arrow.up") }
                    }
                    Text("Для своих файлов доступна проверка одной функции в PPC Lab. Играм Xbox 360 нужны дополнительные системные и графические компоненты.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                Section("Журнал") {
                    Text(result.log).font(.system(.footnote,design:.monospaced)).textSelection(.enabled)
                    ShareLink(item:result.log) { Text("Поделиться журналом") }
                }
            }.navigationTitle("XboxForge").tint(.green)
        }
        #if targetEnvironment(simulator)
        .task {
            if CommandLine.arguments.contains("--test-export") {
                do {
                    result = try ForgeResult.package(Cartridge.pulse,log:"Test")
                    guard let ipa = result.ipa else { fatalError(result.log) }
                    let documents = FileManager.default.urls(for:.documentDirectory,in:.userDomainMask)[0]
                    try Data(contentsOf:ipa).write(to:documents.appendingPathComponent("Pulse.ipa"),options:.atomic)
                } catch { fatalError(error.localizedDescription) }
            }
        }
        #endif
        .fileImporter(isPresented:$importing,allowedContentTypes:[.data]) { selection in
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
