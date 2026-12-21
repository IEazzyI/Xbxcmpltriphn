import SwiftUI
import UIKit
import Metal

struct Disc: Identifiable {
    let id: String
    let name: String
    let titleID: String?
    let icon: Data?
    let count: Int
    let relativePath: String

    init?(_ row: [String:Any]) {
        guard let path = row["path"] as? String, !path.isEmpty else { return nil }
        id = path
        let title = row["title"] as? String ?? ""
        name = title.isEmpty ? URL(fileURLWithPath:path).lastPathComponent : title
        titleID = row["id"] as? String
        icon = row["icon"] as? Data
        count = (row["discs"] as? NSNumber)?.intValue ?? 1
        relativePath = LocalFiles.relativePath(URL(fileURLWithPath:path))
    }
}

func runLocalPowerPC(_ program: Data, _ regs: inout [UInt64]) -> UInt32 {
    guard regs.count == 32, !program.isEmpty, program.count <= 65536 else { return 3 }
    var ram = [UInt8](repeating:0,count:65536)
    return program.withUnsafeBytes { bytes in
        forge_interpret(bytes.bindMemory(to:UInt8.self).baseAddress!,UInt32(program.count),&regs,&ram)
    }
}

private func checkVectorCPU() -> Bool {
    // Generate two distinct byte sequences, merge their upper halfwords and
    // use the last word of the result as input for VMX128 vertex unpacking.
    let code = AOT.encode([
        0x7c00000c, 0x7da0004c,             // lvsl v0 / lvsr v13
        0x1000684c, 0x7c0029ce,             // vmrghh v0,v0,v13 / stvx
        0x13e028c7, 0x1be4fff5, 0x13e031c7, // lvx128 / vupkd3d128 / stvx128
        0x80650000, 0x8085000c,             // read first and last merged words
        0x80e60000, 0x81060004, 0x81260008, 0x8146000c, 0x4e800020
    ])
    var r = [UInt64](repeating:0,count:32)
    r[5] = 0x100
    r[6] = 0x110
    guard runLocalPowerPC(code, &r) == 0 else { return false }
    return r[3] == 0x00011011 && r[4] == 0x06071617 &&
        r[7] == 0x40400607 && r[8] == 0x40401617 && r[9] == 0 && r[10] == 0x3f800000
}

private func checkIndexedStore() -> Bool {
    // stwx r9,r10,r11, then read a word and the first byte at the
    // expected address. Only the low 32 bits of the sum and data are used.
    let code = AOT.encode([0x7d2a592e, 0x80600104, 0x88800104, 0x4e800020])
    var r = [UInt64](repeating:0,count:32)
    r[9] = 0xabcdef0112345678
    r[10] = 0xffff_ffff_ffff_fffc
    r[11] = 0x108
    guard runLocalPowerPC(code, &r) == 0 else { return false }
    return r[3] == 0x12345678 && r[4] == 0x12 && r[10] == 0xffff_ffff_ffff_fffc && r[11] == 0x108
}

@MainActor final class PlayerDelegate: NSObject, UIApplicationDelegate {
    let engine = XFEngine()
    func application(_ application: UIApplication, supportedInterfaceOrientationsFor window: UIWindow?) -> UIInterfaceOrientationMask {
        let allowed = engine.mask
        return allowed.isEmpty ? .allButUpsideDown : allowed
    }
}

@MainActor final class GameLibrary: ObservableObject {
    @Published private(set) var catalog: [Disc] = []
    @Published private(set) var ready = false
    @Published private(set) var state = "Подключение XeniOS…"
    @Published private(set) var running = false
    @Published private(set) var log = [String]()
    @Published private(set) var lastReport = UserDefaults.standard.string(forKey:"XboxForge.Play.powerPCReport")
    @Published var error: String?
    private var engine: XFEngine?
    private var scanning = false
    private var sheet = false
    private var needsRefresh = false
    private let lastAttemptKey = "XboxForge.Play.lastAttempt"

    // Remember only coarse launch stages. If iOS terminates the process, the
    // next launch can show how far the previous request got without storing paths.
    private func checkpoint(_ stage: String?) {
        if let stage {
            let stamp = Date().formatted(date:.abbreviated,time:.standard)
            UserDefaults.standard.set(stamp+" • "+stage,forKey:lastAttemptKey)
        } else {
            UserDefaults.standard.removeObject(forKey:lastAttemptKey)
        }
    }

    private func checkInstall() {
        let bundle = Bundle.main
        let version = bundle.object(forInfoDictionaryKey:"CFBundleShortVersionString") as? String ?? ""
        record("XboxForge Play "+version+" • iOS "+UIDevice.current.systemVersion)
        record("Metal • " + (MTLCreateSystemDefaultDevice()?.name ?? "недоступен"))
        if let last = UserDefaults.standard.string(forKey:lastAttemptKey) {
            record("Предыдущий запуск завершился без сигнала выхода. Последний этап • "+last)
        }
        var probe = [UInt64](repeating:0,count:32)
        probe[1] = 0xff00
        let passed = runLocalPowerPC(Cartridge.sum, &probe)==0 && probe[3]==55 && probe[1]==0xff00
        record(passed ? "PowerPC без JIT • тест стека и вызовов пройден" : "Сбой теста PowerPC")
        record(checkVectorCPU() ? "VMX и VMX128 • тест пройден" : "Сбой теста VMX и VMX128")
        record(checkIndexedStore() ? "STWX • тест записи пройден" : "Сбой теста записи STWX")
    }

    @Published var compiling = false
    var busy: Bool { scanning || sheet || running || compiling }
    var disabled: Bool { !ready || busy }
    var canStop: Bool { running && engine?.active == true }
    static func summary(_ message: String) -> String {
        guard message.hasPrefix("PowerPC •"), let divider = message.range(of:"\n\n") else { return message }
        return String(message[..<divider.lowerBound])
    }

    private func record(_ line: String) {
        log.append(String(line.prefix(line.hasPrefix("PowerPC •") ? 6144 : 600)))
        if log.count > 80 { log.removeFirst(log.count-80) }
    }
    func connect(_ core: XFEngine) {
        guard !ready && !scanning else { return }
        engine = core
        checkInstall()
        core.event = { [weak self] kind, value in
            self?.receive(kind,value)
        }
        if let problem = core.connect() {
            state = "Модуль Xbox 360 недоступен"
            record(problem)
            error = problem
            // Local files are still visible if the embedded engine fails to load.
            scanWithoutEngine()
            return
        }
        ready = true
        record("XeniOS • модуль подключён")
        if Bundle.main.object(forInfoDictionaryKey:"ForgeCPU") as? String == "HybridAOT" {
            record("ARM64 • модуль игры установлен")
        }
        refresh()
    }
    private func receive(_ kind: String, _ value: String) {
        switch kind {
        case "starting":
            running = true
            state = "Запуск игры…"
            let game = catalog.first { $0.id == value }
            checkpoint("Запрошен запуск • " + (game?.titleID ?? "Xbox 360"))
            record("Запрошен запуск • " + (game?.titleID ?? game?.name ?? "Xbox 360"))
        case "end":
            checkpoint(nil)
            running = false
            record("Возврат в библиотеку")
            refresh()
        case "error":
            if value.hasPrefix("PowerPC •"), value.contains("\n\n") {
                let version = Bundle.main.object(forInfoDictionaryKey:"CFBundleShortVersionString") as? String ?? ""
                let header = "XboxForge Play \(version) • " + Date().formatted(date:.abbreviated,time:.standard)
                lastReport = header + "\n" + String(value.prefix(6144))
                UserDefaults.standard.set(lastReport,forKey:"XboxForge.Play.powerPCReport")
            }
            error = value
            if log.last != value { record(value) }
            if engine?.active != true {
                running = false
                state = "Запуск прерван"
            }
        case "status":
            let names = ["Starting…":"Запуск игры…","Closing…":"Выход…"]
            state = names[value] ?? value
            if !state.isEmpty {
                record(state)
                if let stage = names[value] { checkpoint(stage) }
            }
        case "changed":
            if busy { needsRefresh = true } else { refresh() }
        case "log":
            // Keep only interpreter milestones and errors. No paths or controller traces.
            if value.hasPrefix("PowerPC •") {
                if log.last != value { record(value) }
                if running { checkpoint(Self.summary(value)) }
            }
            if value == "xbox360: the game was not started" {
                record("Игра не запустилась")
                if error == nil { error = "Игра не запустилась. Откройте журнал запуска и проверьте файлы игры." }
            }
        default: break
        }
    }

    func rescan() {
        guard let engine else { return }
        if ready { refresh() } else { connect(engine) }
    }
    private func scanWithoutEngine() {
        scanning = true
        Task { @MainActor in
            let files = await Task.detached { (try? LocalFiles.list()) ?? [] }.value
            catalog = files.filter(LocalFiles.isGame).compactMap { url in
                Disc(["path":url.path, "title":LocalFiles.name(url)])
            }
            scanning = false
            record("Локальных игр • \(catalog.count)")
        }
    }
    func refresh() {
        guard let core = engine, ready else { return }
        guard !busy else { needsRefresh = true; return }
        needsRefresh = false
        scanning = true
        state = "Поиск в XboxForge Play…"
        core.scan { [weak self] in
            Task { @MainActor [weak self] in self?.finishScan() }
        }
    }
    private func finishScan() {
        guard let core = engine else { return }
        var paths = Set<String>()
        catalog = core.catalog.compactMap { Disc($0) }
            .filter { paths.insert($0.id).inserted }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        scanning = false
        state = ""
        record("Локальных игр • \(paths.count)")
        if needsRefresh { refresh() }
    }
    func play(_ disc: Disc) {
        guard let core = engine, !disabled else { return }
        if !core.start(disc.id) {
            error = "Не удалось открыть игру. Проверьте, что файл остался в папке XboxForge Play."
            refresh()
        }
    }
    func settings(_ disc: Disc? = nil) {
        guard let core = engine, !disabled else { return }
        sheet = true
        state = "Настройки XeniOS"
        core.settings(disc?.id) { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.sheet = false
                if !self.running { self.refresh() }
            }
        }
    }
    func quit() { engine?.stop() }
}

struct PlayHome: View {
    let engine: XFEngine
    @StateObject private var library = GameLibrary()
    @State private var pulse = false
    @Environment(\.scenePhase) private var phase

    var body: some View {
        TabView {
            NavigationStack {
                List {
                    Section {
                        Button { library.rescan() } label: {
                            Label("Обновить список игр",systemImage:"arrow.clockwise")
                        }.disabled(library.busy).accessibilityIdentifier("scan-local-games")
                        if !library.state.isEmpty {
                            HStack {
                                if library.busy { ProgressView() }
                                Text(library.state)
                            }.font(.subheadline)
                        }
                        if library.canStop {
                            Button("Остановить",role:.destructive) { library.quit() }
                        }
                    } header: {
                        Text("На iPhone → XboxForge Play").textCase(nil)
                    } footer: {
                        Text("Положите ISO или папку игры с default.xex сюда через «Файлы». Игры появятся при возврате в приложение.")
                    }
                    Section("Xbox 360") {
                        if library.catalog.isEmpty && !library.busy {
                            Text("Игры пока не найдены. Дождитесь завершения переноса и обновите список.")
                                .foregroundStyle(.secondary).font(.subheadline)
                                .accessibilityIdentifier("no-local-games")
                        }
                        ForEach(library.catalog) { disc in
                            GameRow(game:disc, library:library)
                        }
                    }
                    Section {
                        Button { library.settings() } label: {
                            Label("Настройки XeniOS",systemImage:"slider.horizontal.3")
                        }.disabled(library.disabled)
                    } footer: {
                        Text("PowerPC без JIT. Совместимость экспериментальная.")
                    }
                    Section("Встроенный тест") {
                        Button { pulse = true } label: {
                            HStack {
                                Image(systemName:"waveform.path.ecg").font(.title2)
                                VStack(alignment:.leading) {
                                    Text("Pulse").bold()
                                    Text("Встроенная игра • интерпретатор PowerPC").font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                Image(systemName:"play.fill")
                            }
                        }.disabled(library.busy)
                    }
                    Section {
                        NavigationLink("Журнал запуска") {
                            List {
                                if let report = library.lastReport {
                                    Button("Скопировать последний отчёт") { UIPasteboard.general.string = report }
                                    Text(report.components(separatedBy:"\n\n").first ?? report)
                                        .font(.system(.caption,design:.monospaced)).textSelection(.enabled)
                                }
                                let text = library.log.joined(separator:"\n")
                                Text(text).font(.system(.footnote,design:.monospaced)).textSelection(.enabled)
                                    .fixedSize(horizontal:false,vertical:true)
                                Button("Скопировать журнал") { UIPasteboard.general.string = text }
                                ShareLink("Поделиться",item:text)
                            }.navigationTitle("Журнал")
                        }
                        NavigationLink("Компоненты и лицензии") { CreditsView() }
                    }
                }
                .navigationTitle("Игры")
            }
            .tabItem { Label("Игры",systemImage:"gamecontroller") }
            ContentView().environmentObject(library).tabItem { Label("Компилятор",systemImage:"hammer") }
        }
        .tint(.green)
        .onAppear { library.connect(engine) }
        .onChange(of: phase) { _, newValue in
            if newValue == .active && !pulse && !library.running { library.rescan() }
        }
        .fullScreenCover(isPresented:$pulse) {
            PulseView().overlay(alignment:.bottomTrailing) {
                Button("Выйти",systemImage:"xmark.circle.fill") { pulse = false }
                    .labelStyle(.iconOnly).font(.title).padding(.trailing,24).padding(.bottom,100)
                    .foregroundStyle(.white)
            }
        }
        .alert("XboxForge Play",isPresented:Binding(get:{ library.error != nil },set:{ if !$0 { library.error = nil } })) {
            if let message = library.error, message.hasPrefix("PowerPC •") {
                Button("Скопировать отчёт") {
                    UIPasteboard.general.string = message
                    library.error = nil
                }
            }
            Button("Закрыть",role:.cancel) { library.error = nil }
        } message: { Text(GameLibrary.summary(library.error ?? "")) }
        #if targetEnvironment(simulator)
        .task {
            if CommandLine.arguments.contains("--test-library") {
                await Task { @MainActor in await testPlayer(library,engine) }.value
            }
        }
        #endif
    }
}

private struct GameRow: View {
    let game: Disc
    @ObservedObject var library: GameLibrary
    var body: some View {
        HStack(spacing:14) {
            Button { library.play(game) } label: {
                HStack(spacing:12) {
                    if let data = game.icon, let image = UIImage(data:data) {
                        Image(uiImage:image).resizable().scaledToFill().frame(width:50,height:50)
                            .clipShape(RoundedRectangle(cornerRadius:10))
                    } else {
                        Image(systemName:"opticaldisc.fill").font(.title).frame(width:50,height:50)
                    }
                    VStack(alignment:.leading,spacing:4) {
                        Text(game.name).font(.headline).foregroundStyle(.primary)
                        if game.name != game.relativePath {
                            Text(game.relativePath).font(.caption).lineLimit(2)
                                .truncationMode(.middle).foregroundStyle(.secondary)
                        }
                        if game.titleID != nil || game.count > 1 {
                            Text([game.titleID,game.count>1 ? "Дисков: \(game.count)" : nil]
                                .compactMap{$0}.joined(separator:" • "))
                                .font(.caption.monospaced()).foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                    Image(systemName:"play.circle.fill").font(.title2).foregroundStyle(.green)
                }.contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityLabel("Запустить " + game.name)
            Button { library.settings(game) } label: {
                Image(systemName:"ellipsis.circle").font(.title2)
            }.buttonStyle(.borderless).accessibilityLabel("Параметры " + game.name)
        }.disabled(library.disabled)
    }
}

private struct CreditsView: View {
    @State private var notices: [String] = []
    var body: some View {
        List {
            if let url = Bundle.main.object(forInfoDictionaryKey:"ForgeRuntimeSource") as? String,
               let source = URL(string:url) { Link("Исходный код XeniOS и модулей",destination:source) }
            ForEach(notices.indices,id:\.self) { i in
                Text(notices[i]).font(.footnote).textSelection(.enabled)
            }
        }.navigationTitle("Лицензии")
        .task {
            guard notices.isEmpty else { return }
            notices = await Task.detached { Self.readNotices() }.value
        }
    }
    nonisolated private static func readNotices() -> [String] {
        var result = [String]()
        if let file = Bundle.main.url(forResource:"Credits",withExtension:"txt"),
           let intro = try? String(contentsOf:file,encoding:.utf8) { result.append(intro) }
        guard let base = Bundle.main.privateFrameworksURL?.appendingPathComponent("XenithXbox360.framework") else { return result }
        for folder in ["DeveloperNotices","Licenses"] {
            let dir = base.appendingPathComponent(folder)
            let files = (try? FileManager.default.contentsOfDirectory(at:dir,includingPropertiesForKeys:nil)) ?? []
            for file in files.sorted(by:{$0.path < $1.path}) where file.pathExtension=="txt" {
                if let data = try? Data(contentsOf:file) {
                    result.append(file.lastPathComponent+"\n"+String(decoding:data,as:UTF8.self))
                }
            }
        }
        if let data = try? Data(contentsOf:base.appendingPathComponent("Acknowledgements.json")),
           let json = try? JSONSerialization.jsonObject(with:data) {
            func visit(_ value:Any) {
                if let rows = value as? [Any] { rows.forEach(visit) }
                if let dict = value as? [String:Any] {
                    if let body = dict["text"] as? String {
                        result.append((dict["name"] as? String ?? "")+"\n"+body)
                    } else { dict.values.forEach(visit) }
                }
            }
            visit(json)
        }
        return result
    }
}
