import Foundation
let template = try Data(contentsOf:URL(fileURLWithPath:CommandLine.arguments[1]))
let dest = URL(fileURLWithPath:CommandLine.arguments[2])
try Cartridge.archive(template:template,source:Cartridge.pulse,destination:dest)
try Cartridge.pulse.write(to:URL(fileURLWithPath:"build/Pulse.ppc"))
let code = try Native.compile(Cartridge.pulse)
let assembly = ".text\n.p2align 2\n.globl _forge_entry\n_forge_entry:\n.byte " + code.map { String($0) }.joined(separator:",") + "\n"
try assembly.write(toFile:"build/pulse.s",atomically:true,encoding:.utf8)
