import SwiftUI

// This app owns the test files. XboxForge only gets access via the iOS picker.
@main struct Source: App {
    init() {
        let fm = FileManager.default
        let docs = fm.urls(for:.documentDirectory,in:.userDomainMask)[0]
        let folder = docs.appendingPathComponent("TestFolder",isDirectory:true)
        try! fm.createDirectory(at:folder,withIntermediateDirectories:true)
        var image = Data(count:0x10000)
        image.append(contentsOf:"MICROSOFT*XBOX*MEDIA".utf8)
        try! image.write(to:docs.appendingPathComponent("DirectDisc.iso"))
        try! image.write(to:folder.appendingPathComponent("FolderDisc.iso"))
        try! Data(count:263).write(to:folder.appendingPathComponent("Notes.txt"))
    }
    var body: some Scene { WindowGroup { Text("Ready for Files") } }
}
