import SwiftUI

// The runner writes into the player's Documents only while this helper
// is in front. It signals completion via our separate test container.
@main struct Transfer: App {
    private let documents = FileManager.default.urls(for:.documentDirectory,in:.userDomainMask)[0]
    @State private var finished = false
    var body: some Scene {
        WindowGroup {
            Text(finished ? "Transfer complete" : "Waiting for files")
                .task {
                    try! Data().write(to:documents.appendingPathComponent("ready"))
                    for _ in 0..<300 {
                        if FileManager.default.fileExists(atPath:documents.appendingPathComponent("done").path) {
                            finished = true
                            break
                        }
                        try? await Task.sleep(nanoseconds:100_000_000)
                    }
                }
        }
    }
}
