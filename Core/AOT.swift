import Foundation

enum AOT {
    static func encode(_ words: [UInt32]) -> Data {
        var data = Data()
        for word in words {
            var n = word.bigEndian
            withUnsafeBytes(of:&n) { data.append(contentsOf:$0) }
        }
        return data
    }

    static func emit(_ words: [UInt32]) throws -> String {
        try Native.translate(encode(words)).source
    }
}
