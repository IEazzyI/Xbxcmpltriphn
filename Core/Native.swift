import Foundation

struct CompileFailure: LocalizedError {
    let reason: String
    init(_ reason: String) { self.reason = reason }
    var errorDescription: String? { reason }
}

// The C++ compiler owns its buffers. Copy them once before releasing the graph.
enum Native {
    struct Product {
        let binary: Data
        let source: String
        let report: String
        let isPulse: Bool
        fileprivate init(binary:Data, source:String, report:String, isPulse:Bool) {
            self.binary = binary
            self.source = source
            self.report = report
            self.isPulse = isPulse
        }
    }

    static func translate(_ input:Data, base:UInt32 = 0, entry:UInt32 = 0) throws -> Product {
        let handle = input.withUnsafeBytes { (bytes:UnsafeRawBufferPointer) in
            forge_compile(bytes.bindMemory(to:UInt8.self).baseAddress,bytes.count,base,entry)
        }
        guard let handle else { throw CompileFailure("Ошибка компилятора PowerPC.") }
        defer { forge_release(handle) }
        let report = String(cString:forge_message(handle))
        let length = forge_length(handle)
        guard length > 0, let bytes = forge_bytes(handle) else { throw CompileFailure(report) }
        return Product(binary:Data(bytes:bytes,count:length),source:String(cString:forge_source(handle)),
                       report:report,isPulse:base == 0 && entry == 0 && input == Cartridge.pulse)
    }

    static func compile(_ input: Data) throws -> Data {
        try translate(input).binary
    }
}
