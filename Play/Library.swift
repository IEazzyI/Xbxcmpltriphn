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
    private var pendingImport: URL?
    @Published private(set) var missing: [String] = []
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
        missing.removeAll()
        #if !targetEnvironment(simulator)
        let modules = [("PlugIns/X360iOSTunnel.appex","Tunnel"),
                       ("Extensions/X360iOSJITHelper.appex","JITHelper")]
        for (path,suffix) in modules {
            let url = bundle.bundleURL.appendingPathComponent(path)
            let expected = (bundle.bundleIdentifier ?? "")+"."+suffix
            guard let component = Bundle(url:url), component.bundleIdentifier == expected,
                  let exe = component.executableURL, FileManager.default.fileExists(atPath:exe.path) else {
                missing.append(suffix)
                record(suffix+" • отсутствует или изменён идентификатор")
                continue
            }
            record(suffix+" • установлен")
        }
        #endif
    }

    var busy: Bool { scanning || transfer || sheet || running }
    var disabled: Bool { !ready || busy }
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
            record(value)
            if engine?.active != true {
                running = false
                state = "Запуск прерван"
            }
        case "status":
            let names = ["Turning on JIT…":"Включение JIT…","Starting…":"Запуск игры…","Closing…":"Выход…"]
            state = names[value] ?? value
            if !state.isEmpty {
                record(state)
                if let stage = names[value] { checkpoint(stage) }
            }
        case "changed":
            if busy { needsRefresh = true } else { refresh() }
        case "log":
            // Never persist paths, pairing information or verbose controller traces.
            if value == "xbox360: the game was not started" {
                record("Игра не запустилась")
                if error == nil { error = "Игра не запустилась. Проверьте JIT, подпись и файлы игры." }
            }
        default: break
        }
    }

    func refresh(afterImport oldPaths: Set<String>? = nil) {
        guard let core = engine, ready else { return }
        guard !busy else { needsRefresh = true; return }
        needsRefresh = false
        scanning = true
        state = "Поиск игр…"
        core.scan { [weak self] in
            Task { @MainActor [weak self] in self?.finishScan(oldPaths) }
        }
    }
    private func finishScan(_ oldPaths: Set<String>?) {
        guard let core = engine else { return }
        var paths = Set<String>()
        catalog = core.catalog.compactMap { Disc($0) }
            .filter { paths.insert($0.id).inserted }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        scanning = false
        state = ""
        if let oldPaths, paths.subtracting(oldPaths).isEmpty {
            error = "Новой игры в библиотеке нет. Проверьте, не добавлена ли она уже, и убедитесь, что файлы полные."
        }
        record("В библиотеке • \(paths.count)")
        if let url = pendingImport {
            pendingImport = nil
            add(url)
        } else if needsRefresh { refresh() }
    }
    func add(_ url: URL) {
        if scanning {
            pendingImport = url
            return
        }
        guard let core = engine, !disabled else { return }
        transfer = true
        state = "Копирование игры…"
        wasIdleDisabled = UIApplication.shared.isIdleTimerDisabled
        UIApplication.shared.isIdleTimerDisabled = true
        let oldPaths = Set(catalog.map(\.id))
        core.add(url,progress:{ [weak self] fraction in
            guard let self, self.transfer, fraction.isFinite else { return }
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
        if let problem {
            error = problem
            record(problem)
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
    @State private var picking = false
    @State private var folder = false
    @State private var pulse = false
    @Environment(\.scenePhase) private var phase

    var body: some View {
        TabView {
            NavigationStack {
                List {
                    Section {
                        Menu {
                            Button("Образ ISO, ZAR или файл игры",systemImage:"opticaldisc") {
                                folder = false; picking = true
                            }
                            Button("Папка игры",systemImage:"folder") {
                                folder = true; picking = true
                            }
                        } label: {
                            Label("Добавить игру",systemImage:"plus.circle.fill").font(.headline)
                        }.disabled(library.disabled)
                        Button { library.settings() } label: {
                            Label("Настройки XeniOS и JIT",systemImage:"slider.horizontal.3")
                        }.disabled(library.disabled)
                        if !library.missing.isEmpty {
                            Label("Проверьте подпись расширений " + library.missing.joined(separator:", ") +
                                  ". Встроенное подключение JIT может не работать.",systemImage:"exclamationmark.triangle")
                                .font(.footnote).foregroundStyle(.orange)
                        }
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
                        Text("Для игр Xbox 360 нужен JIT. Перед первым запуском откройте Developer Connection в настройках XeniOS.")
                    }
                    Section("Xbox 360") {
                        if library.catalog.isEmpty && !library.busy {
                            Text("Добавьте свой образ ISO или папку целиком вместе с default.xex. Для копии понадобится свободное место размером с игру.")
                                .foregroundStyle(.secondary).font(.subheadline)
                        }
                        ForEach(library.catalog) { disc in
                            GameRow(game:disc, library:library)
                        }
                    }
                    Section("Без JIT") {
                        Button { pulse = true } label: {
                            HStack {
                                Image(systemName:"waveform.path.ecg").font(.title2)
                                VStack(alignment:.leading) {
                                    Text("Pulse").bold()
                                    Text("Встроенная игра • PowerPC → ARM64").font(.caption).foregroundStyle(.secondary)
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
            if newValue == .active && !library.disabled && !picking && !pulse { library.refresh() }
        }
        .fileImporter(isPresented:$picking,allowedContentTypes:folder ? [.folder] : [.data]) { result in
            switch result {
            case .success(let url): library.add(url)
            case .failure(let error): library.error = error.localizedDescription
            }
        }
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
                await testPlayer(library)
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
