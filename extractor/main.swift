import Foundation

let args = CommandLine.arguments
let disc = try Disc(url: URL(fileURLWithPath: args[1]))
try disc.extract(to: URL(fileURLWithPath: args[2])) { _, _ in }
print(disc.files.map(\.path).sorted())
