import SwiftUI
import UniformTypeIdentifiers
import UIKit
import Metal

struct Disc: Identifiable {
    let id: String
    let name: String
    let titleID: String?
    let icon: Data?
    let count: Int
    let isLinked: Bool

    init?(_ row: [String:Any]) {
        guard let path = row["path"] as? String, !path.isEmpty else { return nil }
        id = path
        let title = row["title"] as? String ?? ""
        name = title.isEmpty ? URL(fileURLWithPath:path).lastPathComponent : title
        titleID = row["id"] as? String
        icon = row["icon"] as? Data
        count = (row["discs"] as? NSNumber)?.intValue ?? 1
        isLinked = (row["external"] as? NSNumber)?.boolValue ?? false
    }
}

func runLocalPowerPC(_ program: Data, _ regs: inout [UInt64]) -> UInt32 {
    guard regs.count == 32, !program.isEmpty, program.count <= 65536 else { return 3 }
    var ram = [UInt8](repeating:0,count:65536)
    return program.withUnsafeBytes { bytes in
        forge_interpret(bytes.bindMemory(to:UInt8.self).baseAddress!,UInt32(program.count),&regs,&ram)
    }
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
    @Published private(set) var progress: Double?
    @Published private(set) var running = false
    @Published private(set) var log = [String]()
    @Published var error: String?
    private var engine: XFEngine?
    private var transfer = false
    private var scanning = false
    private var sheet = false
    private var needsRefresh = false
    private var wasIdleDisabled = false
    let browser = XboxFileBrowser()
    @Published private(set) var importNote: String?
    @Published private(set) var importFailed = false
    @Published private var activePicker: XboxPickerMode?
    private struct Selection {
        let source: XboxSource
        let folder: Bool
    }
    private var pendingImport: Selection?
    private var activeImport: Selection?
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
    }

    var busy: Bool { scanning || transfer || sheet || running }
    var disabled: Bool { !ready || busy || activePicker != nil }
    var canChoose: Bool {
        activePicker == nil && pendingImport == nil && !transfer && !sheet && !running
    }
    private func report(_ message: String, failed: Bool = false) {
        importFailed = failed
        importNote = message
        record(message)
    }
    func choose(_ mode: XboxPickerMode) {
        guard canChoose else { return }
        error = nil
        activePicker = mode
        importNote = nil
        record(mode == .gameFolder ? "Открыт выбор папки" : "Открыт выбор файла")
        browser.present(mode) { [weak self] answer in
            guard let self else { return }
            self.activePicker = nil
            switch answer {
            case .unavailable:
                self.report("Не удалось получить выбор из «Файлов». Используйте папку games.",failed:true)
            case .cancelled:
                self.report("Выбор отменён")
            case .picked(let source):
                self.accept(source,folder:mode == .gameFolder)
            }
        }
    }
    func openURL(_ url: URL, using core: XFEngine) {
        guard url.isFileURL else { return }
        let source = XboxSource(url)
        if engine == nil { connect(core) }
        accept(source,folder:url.hasDirectoryPath)
    }
    private func accept(_ source: XboxSource, folder: Bool) {
        guard canChoose else {
            report("Дождитесь завершения текущей операции и выберите игру ещё раз.",failed:true)
            return
        }
        let name = source.url.lastPathComponent
        report((folder ? "Выбрана папка • " : "Выбран файл • ") + name)
        if !ready, let engine { connect(engine) }
        enqueue(Selection(source:source,folder:folder))
    }
    func rescanLocal() {
        guard !disabled else { return }
        importNote = nil
        record("Проверка Xbox 360/games")
        refresh(local:true)
    }
    var canStop: Bool { running && engine?.active == true }

    private func record(_ line: String) {
        log.append(String(line.prefix(600)))
        if log.count > 80 { log.removeFirst(log.count-80) }
    }
    func connect(_ core: XFEngine) {
        guard !ready else { return }
        engine = core
        checkInstall()
        core.event = { [weak self] kind, value in
            self?.receive(kind,value)
        }
        if let problem = core.connect() {
            state = "Модуль Xbox 360 недоступен"
            record(problem)
            error = problem
            return
        }
        ready = true
        record("XeniOS • модуль подключён")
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
                if running { checkpoint(value) }
            }
            if value == "xbox360: the game was not started" {
                record("Игра не запустилась")
                if error == nil { error = "Игра не запустилась. Откройте журнал запуска и проверьте файлы игры." }
            }
        default: break
        }
    }

    func refresh(afterImport oldPaths: Set<String>? = nil, local: Bool = false) {
        guard let core = engine, ready else { return }
        guard !busy else { needsRefresh = true; return }
        needsRefresh = false
        scanning = true
        state = "Поиск игр…"
        core.scan { [weak self] in
            Task { @MainActor [weak self] in self?.finishScan(oldPaths,local:local) }
        }
    }
    private func finishScan(_ oldPaths: Set<String>?, local: Bool) {
        guard let core = engine else { return }
        var paths = Set<String>()
        catalog = core.catalog.compactMap { Disc($0) }
            .filter { paths.insert($0.id).inserted }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        scanning = false
        state = ""
        if let oldPaths {
            if paths.subtracting(oldPaths).isEmpty {
                report("Файлы в библиотеке. Новых игр не найдено. Проверьте, нет ли игры в списке и все ли данные на месте.",failed:true)
            } else {
                report("Игра добавлена в библиотеку")
            }
        } else if local {
            report(paths.isEmpty ? "В games игр не найдено. Поместите туда ISO или папку с default.xex." :
                       "В библиотеке игр • \(paths.count)", failed:paths.isEmpty)
        }
        record("В библиотеке • \(paths.count)")
        if let selection = pendingImport {
            pendingImport = nil
            enqueue(selection)
        } else if needsRefresh { refresh() }
    }
    private func enqueue(_ selection: Selection) {
        if scanning {
            pendingImport = selection
            state = "Ожидание завершения поиска…"
            return
        }
        guard let core = engine, ready, !busy else {
            report(error ?? "Импорт недоступен. Проверьте подключение модуля Xbox 360 в журнале.",failed:true)
            return
        }
        activeImport = selection
        transfer = true
        state = "Проверка файлов…"
        wasIdleDisabled = UIApplication.shared.isIdleTimerDisabled
        UIApplication.shared.isIdleTimerDisabled = true
        let oldPaths = Set(catalog.map(\.id))
        core.add(selection.source.url,folder:selection.folder,progress:{ [weak self] fraction in
            guard let self, self.transfer, fraction.isFinite else { return }
            if self.progress == nil { self.state = "Копирование игры…" }
            let next = min(1,max(0,fraction))
            if next-(self.progress ?? -1) >= 0.005 || next==1 { self.progress = next }
        },completion:{ [weak self] problem in
            Task { @MainActor [weak self] in self?.finishImport(problem, oldPaths) }
        })
    }
    private func finishImport(_ problem: String?, _ oldPaths: Set<String>) {
        UIApplication.shared.isIdleTimerDisabled = wasIdleDisabled
        progress = nil
        transfer = false
        activeImport = nil
        if let problem {
            // A fast failure can arrive while the picker is still animating
            // away. Inline feedback remains visible after that transition.
            report(problem,failed:true)
            state = ""
            if needsRefresh { refresh() }
        } else {
            record("Импорт завершён")
            refresh(afterImport:oldPaths)
        }
    }
    func play(_ disc: Disc) {
        guard let core = engine, !disabled else { return }
        if !core.start(disc.id) {
            error = "Не удалось открыть игру. Обновите библиотеку."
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
                        Button { library.choose(.gameFile) } label: {
                            Label("Выбрать ISO или файл игры",systemImage:"opticaldisc")
                        }.accessibilityIdentifier("choose-game-file").disabled(!library.canChoose)
                        Button { library.choose(.gameFolder) } label: {
                            Label("Выбрать папку игры",systemImage:"folder")
                        }.accessibilityIdentifier("choose-game-folder").disabled(!library.canChoose)
                        if let note = library.importNote {
                            Text(note).font(.subheadline)
                                .foregroundStyle(library.importFailed ? Color.orange : Color.secondary)
                                .textSelection(.enabled).accessibilityIdentifier("import-note")
                        }
                        Button { library.settings() } label: {
                            Label("Настройки XeniOS",systemImage:"slider.horizontal.3")
                        }.disabled(library.disabled)
                        if !library.state.isEmpty {
                            HStack {
                                if library.busy { ProgressView() }
                                Text(library.state)
                                if let part = library.progress {
                                    Spacer()
                                    Text(part,format:.percent.precision(.fractionLength(0))).monospacedDigit()
                                }
                            }.font(.subheadline)
                            if let part = library.progress { ProgressView(value:part) }
                        }
                        if library.canStop {
                            Button("Остановить",role:.destructive) { library.quit() }
                        }
                    } footer: {
                        Text("PowerPC без JIT. Совместимость экспериментальная. Возможны низкая скорость и остановки на неподдерживаемых командах.")
                    }
                    Section("Xbox 360") {
                        if library.catalog.isEmpty && !library.busy {
                            Text("Нажмите на ISO или зайдите в папку с одним ISO либо с default.xex и нажмите «Открыть». В режиме папки файлы серые.")
                                .foregroundStyle(.secondary).font(.subheadline)
                        }
                        ForEach(library.catalog) { disc in
                            GameRow(game:disc, library:library)
                        }
                    }
                    Section {
                        Button { library.rescanLocal() } label: {
                            Label("Найти игры в games",systemImage:"folder.badge.magnifyingglass")
                        }.disabled(library.disabled).accessibilityIdentifier("scan-local-games")
                    } header: {
                        Text("Без окна выбора")
                    } footer: {
                        Text("В «Файлах» поместите ISO или папку в «На iPhone → XboxForge Play → Xbox 360 → games». Нажмите «Найти игры в games». Повторная копия не нужна.")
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
                                let text = library.log.joined(separator:"\n")
                                Text(text).font(.system(.footnote,design:.monospaced)).textSelection(.enabled)
                                ShareLink("Поделиться",item:text)
                            }.navigationTitle("Журнал")
                        }
                        NavigationLink("Компоненты и лицензии") { CreditsView() }
                    }
                }
                .navigationTitle("Игры")
                .toolbar {
                    Button("Обновить",systemImage:"arrow.clockwise") {
                        if library.ready { library.refresh() } else { library.connect(engine) }
                    }.disabled(library.busy)
                }
            }
            .tabItem { Label("Игры",systemImage:"gamecontroller") }
            ContentView().tabItem { Label("Компилятор",systemImage:"hammer") }
        }
        .tint(.green)
        .onAppear { library.connect(engine) }
        .onChange(of: phase) { _, newValue in
            if newValue == .active && !library.disabled && library.canChoose && !pulse { library.refresh() }
        }
        .background(XboxBrowserAnchor(browser:library.browser))
        .onOpenURL { url in library.openURL(url,using:engine) }
        .fullScreenCover(isPresented:$pulse) {
            PulseView().overlay(alignment:.bottomTrailing) {
                Button("Выйти",systemImage:"xmark.circle.fill") { pulse = false }
                    .labelStyle(.iconOnly).font(.title).padding(.trailing,24).padding(.bottom,100)
                    .foregroundStyle(.white)
            }
        }
        .alert("XboxForge Play",isPresented:Binding(get:{ library.error != nil },set:{ if !$0 { library.error = nil } })) {
            Button("Закрыть",role:.cancel) { library.error = nil }
        } message: { Text(library.error ?? "") }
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
                        Text([game.titleID,game.count>1 ? "Дисков: \(game.count)" : nil,
                              game.isLinked ? "Внешняя папка" : nil].compactMap{$0}.joined(separator:" • "))
                            .font(.caption.monospaced()).foregroundStyle(.secondary)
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
