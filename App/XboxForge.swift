import SwiftUI

@main struct XboxForge: App {
    #if FORGE_PLAY
    @UIApplicationDelegateAdaptor(PlayerDelegate.self) private var delegate
    var body: some Scene { WindowGroup { PlayHome(engine:delegate.engine) } }
    #else
    var body: some Scene { WindowGroup { ContentView() } }
    #endif
}
struct ContentView: View {
    #if !FORGE_PLAY
    @StateObject private var browser = XboxFileBrowser()
    #endif
    #if FORGE_PLAY
    @EnvironmentObject private var library: GameLibrary
    @State private var gameExport = false
    #endif
    @State private var busy = false
    @State private var result = ForgeResult(log:"Выберите файл для анализа.")
    @MainActor private func compile(_ input: Data, name: String) {
        busy = true
        #if FORGE_PLAY
        gameExport = false
        #endif
        result = ForgeResult(log:"Компиляция PowerPC…")
        Task { @MainActor in
            defer { busy = false }
            do {
                result = try await Task.detached {
                    try ForgeResult.package(input,log:name+" • PowerPC\n")
                }.value
            } catch { result = ForgeResult(log:error.localizedDescription) }
        }
    }
    private var resultForLab: Bool {
        #if FORGE_PLAY
        return !gameExport
        #else
        return true
        #endif
    }
    var body: some View {
        NavigationStack {
            List {
                #if FORGE_PLAY
                Section {
                    NavigationLink {
                        LocalCompilerFiles { file in analyze(file) }
                    } label: {
                        Label("Собрать IPA из ISO или XEX",systemImage:"hammer.fill")
                    }.disabled(busy || library.disabled)
                    if gameExport {
                        if busy { ProgressView("Сборка ARM64 на iPhone…") }
                        Text(result.log).font(.system(.footnote,design:.monospaced)).textSelection(.enabled)
                        if let ipa = result.ipa {
                            ShareLink(item:ipa) { Label("Поделиться IPA",systemImage:"square.and.arrow.up") }
                            Text("Подпиши IPA тем же сертификатом с тем же Bundle ID. Установи поверх XboxForge Play и запусти игру из «Игр». Сохрани ISO или папку игры.").font(.footnote)
                        }
                    }
                } header: {
                    Text("Xbox 360 → ARM64")
                } footer: {
                    Text("Игра из папки XboxForge Play. Результат появится в «Сборках». Часть команд выполняет интерпретатор без JIT.")
                }
                #endif
                Section("Запуск без JIT") {
                    Button { compile(Cartridge.pulse, name:"Pulse") } label: {
                        Label("Собрать игру Pulse",systemImage:"gamecontroller.fill")
                    }.disabled(busy)
                    Text("Нажимай на кнопку в зелёной зоне. Серия попаданий даёт больше очков.").font(.footnote)
                }
                Section("PowerPC → ARM64") {
                    Button { compile(Cartridge.sum, name:"Сумма 1…10") } label: {
                        Label("Собрать тест функций",systemImage:"function")
                    }.disabled(busy)
                    Text("В PPC Lab введи 0 в r3 и нажми «Выполнить ARM64». После вызова функции и 10 повторов в r3 будет 55 (0x37).").font(.footnote)
                    #if !FORGE_PLAY
                    Button { openCompilerFile() } label: {
                        Label("Выбрать ISO, XEX или PPC",systemImage:"folder")
                    }.disabled(busy)
                    #endif
                    if busy && resultForLab { ProgressView("Чтение и компиляция…") }
                    if resultForLab, let ipa = result.ipa {
                        ShareLink(item:ipa) { Label("Сохранить " + ipa.lastPathComponent,systemImage:"shippingbox.fill") }
                        Text("Подпиши и установи IPA отдельно.").font(.footnote)
                    }
                    if let file = result.output {
                        ShareLink(item:file) { Label("Сохранить код ARM64",systemImage:"square.and.arrow.up") }
                    }
                    if let cpp = result.cpp {
                        ShareLink(item:cpp) { Label("Сохранить исходник C++",systemImage:"chevron.left.forwardslash.chevron.right") }
                    }
                    Text("PPC Lab проверяет функции, циклы и обращения к 64 КиБ памяти. Для запуска игр Xbox 360 откройте вкладку «Игры» в XboxForge Play.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                Section("Журнал") {
                    if resultForLab { Text(result.log).font(.system(.footnote,design:.monospaced)).textSelection(.enabled) }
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
                    let lab = try ForgeResult.package(Cartridge.sum,log:"Test")
                    guard let labIPA = lab.ipa else { fatalError(lab.log) }
                    try Data(contentsOf:labIPA).write(to:documents.appendingPathComponent("PPC-Lab.ipa"),options:.atomic)
                    try Data(contentsOf:ipa).write(to:documents.appendingPathComponent("Pulse.ipa"),options:.atomic)
                } catch { fatalError(error.localizedDescription) }
            }
        }
        #endif
        #if !FORGE_PLAY
        .background(XboxBrowserAnchor(browser:browser))
        #endif
    }
    #if !FORGE_PLAY
    private func openCompilerFile() {
        browser.present { answer in
            switch answer {
            case .cancelled: break
            case .unavailable: result = ForgeResult(log:"Не удалось открыть «Файлы». Повторите выбор.")
            case .picked(let source): analyze(source.url,keeping:source)
            }
        }
    }
    #endif
    private func analyze(_ file: URL, keeping lease: AnyObject? = nil) {
        busy = true
        #if FORGE_PLAY
        gameExport = ["iso","xex"].contains(file.pathExtension.lowercased())
        library.compiling = gameExport
        #endif
        result = ForgeResult(log:"Открытие файла…")
        Task { @MainActor in
            defer {
                busy = false
                #if FORGE_PLAY
                if library.compiling { library.compiling = false; library.rescan() }
                #endif
            }
            do {
                result = try await Task.detached(priority:.userInitiated) {
                    try withExtendedLifetime(lease) {
                        #if FORGE_PLAY
                        if ["iso","xex"].contains(file.pathExtension.lowercased()) {
                            return try ForgeGame.build(file)
                        }
                        #endif
                        return try ForgeResult.build(file)
                    }
                }.value
            } catch { result = ForgeResult(log:error.localizedDescription) }
        }
    }
}
