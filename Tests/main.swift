import Foundation
let add = try PPCInstruction.decode(0x38600005)
precondition(add == .addImmediate(3,0,5))
let ori = try PPCInstruction.decode(0x60640001)
precondition(ori == .orImmediate(4,3,1))
let branch = try PPCInstruction.decode(0x4bfffffc)
precondition(branch == .branch(-4,false,false))
let source = try AOT.emit([0x38600005,0x60640001,0x4e800020])
precondition(source.contains("r[3]"))
print("PPC subset tests passed")

let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true)
defer { try? FileManager.default.removeItem(at:dir) }
let ppc = Data([0x38,0x60,0xff,0xff, 0x48,0,0,8, 0,0,0,0, 0x38,0x83,0,6, 0x60,0x85,0,2, 0x4e,0x80,0,0x20])
let native = try Native.compile(ppc)
precondition(!native.isEmpty && native.count % 4 == 0)
for bad in [Data(),Data([1]),Data([0,0,0,0]),Data([0x48,0,0,0]),Data(ppc.dropLast(4))] {
    precondition((try? Native.compile(bad)) == nil)
}
var image = Data(count:512)
func put(_ i:Int,_ v:UInt32) {
    var n = v.bigEndian
    withUnsafeBytes(of:&n) { image.replaceSubrange(i..<i+4,with:$0) }
}
put(0,0x58455832); put(8,256); put(16,80); put(20,3)
put(24,0x10100); put(28,0x82000100); put(32,0x10201); put(36,0x82000000)
put(40,0x3ff); put(44,48); put(48,8); put(256,0x4d5a0000)
image.append(ppc)
let file = dir.appendingPathComponent("sample.xex")
try image.write(to:file)
let built = try ForgeResult.build(file)
guard let out = built.output else { fatalError(built.log) }
let bytes = try Data(contentsOf:out)
precondition(bytes == native)
var iso = Data(count:34*2048)
let root = 33*2048
iso.replaceSubrange(65536..<65556,with:"MICROSOFT*XBOX*MEDIA".utf8)
iso[65556] = 33
iso[65560] = 25
iso[root+4] = 34
iso[root+8] = UInt8(image.count & 255)
iso[root+9] = UInt8(image.count >> 8)
iso[root+13] = 11
iso.replaceSubrange(root+14..<root+25,with:"default.xex".utf8)
iso.append(image)
let disc = dir.appendingPathComponent("test.iso")
try iso.write(to:disc)
let imported = try ForgeResult.build(disc)
guard let discOut = imported.output else { fatalError(imported.log) }
let discBytes = try Data(contentsOf:discOut)
precondition(discBytes == native)
iso[root+9] = 1
try iso.write(to:disc)
let truncated = try ForgeResult.build(disc)
precondition(truncated.output == nil)
put(52,1)
try image.write(to:file)
let rejected = try ForgeResult.build(file)
precondition(rejected.output == nil)
let assembly = ".text\n.globl _entry\n_entry:\n.byte " + native.map { String($0) }.joined(separator:",") + "\n"
try assembly.write(toFile:"entry.s",atomically:true,encoding:.utf8)
print("Native emitter and synthetic XEX tests passed")

// Synthetic metadata and sparse Basic blocks. No game payload.
put(20,4); put(48,0x40006); put(52,96)
put(44,128); put(108,0x5553088c); put(100,0x12000304)
put(128,24); put(132,1)
put(136,128); put(140,128)
put(144,UInt32(ppc.count)); put(148,0)
image.removeSubrange(384..<512)
try image.write(to:file)
let sparse = try ForgeResult.build(file)
guard let sparseOut = sparse.output else { fatalError(sparse.log) }
let sparseData = try Data(contentsOf:sparseOut)
precondition(sparseData == native && sparse.log.contains("Far Cry 3") && sparse.log.contains("1.2.3.4"))
put(132,0x10002)
try image.write(to:file)
let protected = try ForgeResult.build(file)
precondition(protected.output == nil && protected.log.contains("LZX") && protected.log.contains("5553088C"))
put(132,1); put(144,UInt32.max)
try image.write(to:file)
let corrupt = try ForgeResult.build(file)
precondition(corrupt.output == nil)
let loop = try Native.translate(Cartridge.sum)
precondition(loop.report.contains("Функций: 2") && loop.report.contains("вызовов: 1"))
precondition(!loop.isPulse && loop.source.contains("goto L0x00000024"))
let earlier = AOT.encode([0x38630001,0x4e800020,0x7c0802a6,0x4bfffff5,0x7c0803a6,0x4e800020])
let before = try Native.translate(earlier,base:0x82000000,entry:0x82000008)
precondition(before.source.contains("case 0x82000010u"))
guard let cpp = sparse.cpp else { fatalError(sparse.log) }
let exported = try String(contentsOf:cpp,encoding:.utf8)
precondition(exported.contains("forge_entry") && exported.contains("L0x82000100"))
print("Sparse block, title detection, C++ export and control flow checks passed")
