import SwiftUI

// The compiler lists only data in the application's public Documents directory.
// The player normally gets metadata and multi-disc grouping from XeniOS.
enum LocalFiles {
    static let documents = FileManager.default.urls(for:.documentDirectory,in:.userDomainMask)[0]
    static func relativePath(_ url: URL) -> String {
        let root = documents.resolvingSymlinksInPath().path + "/"
        let path = url.resolvingSymlinksInPath().path
        return path.hasPrefix(root) ? String(path.dropFirst(root.count)) : url.lastPathComponent
    }
    static func name(_ url: URL) -> String {
        ["default.xex","default.xbe"].contains(url.lastPathComponent.lowercased())
            ? url.deletingLastPathComponent().lastPathComponent : url.lastPathComponent
    }
    static func isGame(_ url: URL) -> Bool {
        ["iso","zar"].contains(url.pathExtension.lowercased()) ||
            ["default.xex","default.xbe"].contains(url.lastPathComponent.lowercased())
    }
    static func list() throws -> [URL] {
        let keys: Set<URLResourceKey> = [.isDirectoryKey,.isRegularFileKey,.isSymbolicLinkKey]
        guard let entries = FileManager.default.enumerator(at:documents,
            includingPropertiesForKeys:Array(keys),options:[.skipsHiddenFiles],
            errorHandler:{ _, _ in true }) else { throw CocoaError(.fileReadNoPermission) }
        var files = [URL]()
        for case let url as URL in entries {
            try Task.checkCancellation()
            guard let values = try? url.resourceValues(forKeys:keys), values.isSymbolicLink != true else {
                entries.skipDescendants()
                continue
            }
            let ext = url.pathExtension.lowercased()
            if values.isDirectory == true {
                if ["part","data"].contains(ext) || ["cache","cache_host"].contains(url.lastPathComponent.lowercased()) {
                    entries.skipDescendants()
                }
            } else if values.isRegularFile == true &&
                      (isGame(url) || ["ppc","xex"].contains(ext)) {
                files.append(url)
            }
        }
        return files.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
    }
}

struct LocalCompilerFiles: View {
    let analyze: (URL) -> Void
    @State private var files = [URL]()
    @State private var status = "Поиск файлов…"
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase

    var body: some View {
        List {
            Section("На iPhone → XboxForge Play") {
                if files.isEmpty { Text(status).foregroundStyle(.secondary) }
                ForEach(files,id:\.self) { file in
                    Button(LocalFiles.relativePath(file)) {
                        analyze(file)
                        dismiss()
                    }
                }
            }.textCase(nil)
        }.navigationTitle("Файлы XboxForge")
        .task(id:phase) {
            guard phase == .active else { return }
            do {
                let found = try await Task.detached {
                    try LocalFiles.list().filter { ["iso","xex","ppc"].contains($0.pathExtension.lowercased()) }
                }.value
                try Task.checkCancellation()
                files = found
                status = "Положите ISO, XEX или PPC в папку приложения через «Файлы»."
            } catch {
                if !Task.isCancelled { status = error.localizedDescription }
            }
        }
    }
}
