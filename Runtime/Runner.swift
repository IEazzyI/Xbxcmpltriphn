import SwiftUI
import UIKit
import AudioToolbox
import GameController
import Combine

#if !FORGE_PLAY
@main struct ForgeRun: App {
    var body: some Scene {
        WindowGroup {
            if Bundle.main.object(forInfoDictionaryKey:"ForgePulse") as? Bool == true {
                PulseView()
            } else { RegisterView() }
        }
    }
}

#endif

@discardableResult
private func execute(_ r: inout [UInt64]) -> UInt32 {
    precondition(r.count == 32)
    var ram = [UInt8](repeating:0,count:65536)
    return r.withUnsafeMutableBufferPointer { buf in
        ram.withUnsafeMutableBufferPointer { bytes in
            forge_entry(buf.baseAddress!,bytes.baseAddress!)
        }
    }
}

struct RegisterView: View {
    private static func initial() -> [UInt64] {
        var r = [UInt64](repeating:0,count:32)
        r[1] = 0xff00
        return r
    }
    @State private var regs = RegisterView.initial()
    @State private var status = ""
    @State private var argument = "0"
    @State private var runs = 0
    var body: some View {
        NavigationStack {
            List {
                Section("Программа PowerPC") {
                    TextField("r3 · целое число",text:$argument).keyboardType(.numbersAndPunctuation)
                    Button("Выполнить ARM64") {
                        guard let n = Int64(argument) else { return }
                        regs[3] = UInt64(bitPattern:n)
                        let code = execute(&regs)
                        switch code {
                        case 0: status = "Завершено"
                        case 1: status = "Остановлено после 65 536 инструкций"
                        case 2: status = "Адрес за пределами 64 КиБ"
                        default: status = "Недопустимый возврат или условие"
                        }
                        runs += 1
                    }.disabled(Int64(argument) == nil)
                    Button("Обнулить") { regs = Self.initial(); runs = 0; argument = "0"; status = "" }
                    if !status.isEmpty { Text(status).font(.headline) }
                    Text("Память очищается перед запуском. Регистры сохраняются до сброса. Начальный r1 = 0xFF00.").font(.footnote)
                }
                Section("Регистры • запусков \(runs)") {
                    ForEach(0..<32,id:\.self) { i in
                        LabeledContent("r\(i)",value:String(format:"%016llX",regs[i])).monospaced()
                    }
                }
            }.navigationTitle("PPC Lab")
            #if targetEnvironment(simulator)
            .task {
                if CommandLine.arguments.contains("--test-sum") {
                    var check = Self.initial()
                    precondition(execute(&check) == 0 && check[3] == 55 && check[1] == 0xff00)
                    let docs = FileManager.default.urls(for:.documentDirectory,in:.userDomainMask)[0]
                    try! Data("PASS".utf8).write(to:docs.appendingPathComponent("sum.txt"),options:.atomic)
                }
            }
            #endif
        }
    }
}

struct PulseView: View {
    @State private var r: [UInt64] = {
        var regs = [UInt64](repeating:0,count:32)
        regs[8] = 3
        return regs
    }()
    @State private var target = 64
    @State private var start = ProcessInfo.processInfo.systemUptime
    @State private var last = -1.0
    @State private var pressed = false
    @State private var info = "Нажми, когда маркер в зелёной зоне"
    @AppStorage("best") private var best = 0
    @Environment(\.scenePhase) private var phase
    let ticks = Timer.publish(every:1/60.0,on:.main,in:.common).autoconnect()
    @State private var pos = 0.0
    private var mint: Color { Color(red:0.32,green:1,blue:0.73) }
    var body: some View {
        ZStack {
            LinearGradient(colors:[Color(red:0.05,green:0.09,blue:0.15),.black],
                           startPoint:.topLeading,endPoint:.bottomTrailing).ignoresSafeArea()
            VStack(spacing:18) {
                HStack {
                    Text("PULSE").tracking(5).bold()
                    Spacer()
                    Text("РЕКОРД  \(best)").monospacedDigit()
                }.foregroundStyle(mint)
                Spacer(minLength:0)
                Text(String(r[5])).font(.system(size:68,weight:.heavy,design:.rounded)).monospacedDigit()
                HStack {
                    Text(String(repeating:"♥ ",count:Int(r[8]))).foregroundStyle(.pink)
                    Spacer()
                    Text("СЕРИЯ  ×\(r[6])").monospacedDigit()
                }
                GeometryReader { proxy in
                    let width = proxy.size.width
                    ZStack(alignment:.leading) {
                        Capsule().fill(.white.opacity(0.12)).frame(height:28)
                        Capsule().fill(mint.opacity(0.85)).frame(width:width*0.19,height:28)
                            .offset(x:width*(CGFloat(target)-9.5)/100)
                        Capsule().fill(.white).frame(width:5,height:54)
                            .shadow(color:.white,radius:7).offset(x:width*CGFloat(pos)/100-2.5)
                    }.frame(height:60)
                }.frame(height:60)
                Text(info).font(.subheadline).foregroundStyle(.white.opacity(0.85))
                Spacer(minLength:0)
                Button(action:tap) {
                    Text(r[8] == 0 ? "Ещё раз" : "Поймать")
                        .font(.title3.bold()).frame(maxWidth:.infinity).padding(.vertical,14)
                }.buttonStyle(.borderedProminent).tint(mint).foregroundStyle(.black)
            }.padding(26).foregroundStyle(.white)
        }
        #if targetEnvironment(simulator)
        .task {
            if CommandLine.arguments.contains("--test-score") {
                var check = [UInt64](repeating:0,count:32)
                check[3] = 40; check[4] = 40; check[8] = 3
                precondition(execute(&check) == 0)
                precondition(check[5] == 1 && check[6] == 1 && check[8] == 3)
                check[3] = 80
                precondition(execute(&check) == 0)
                precondition(check[5] == 1 && check[6] == 0 && check[8] == 2)
                let docs = FileManager.default.urls(for:.documentDirectory,in:.userDomainMask)[0]
                try! Data("PASS".utf8).write(to:docs.appendingPathComponent("score.txt"),options:.atomic)
            }
        }
        #endif
        .onReceive(ticks) { _ in
            guard phase == .active else { return }
            let now = ProcessInfo.processInfo.systemUptime
            if r[8] > 0 {
                let speed = 85.0
                let x = ((now-start)*speed).truncatingRemainder(dividingBy:200)
                pos = 100 - abs(100-x)
            }
            let down = GCController.controllers().contains { $0.extendedGamepad?.buttonA.isPressed == true }
            if down && !pressed { tap() }
            pressed = down
        }
    }
    private func tap() {
        let now = ProcessInfo.processInfo.systemUptime
        guard now-last > 0.16 else { return }
        last = now
        if r[8] == 0 {
            r = Array(repeating:0,count:32); r[8] = 3
            start = now; target = 64; pos = 0; info = "Новая попытка"
            return
        }
        r[3] = UInt64(pos.rounded()); r[4] = UInt64(target)
        #if FORGE_PLAY
        guard runLocalPowerPC(Cartridge.pulse, &r) == 0 else {
            info = "Ошибка выполнения PowerPC"
            return
        }
        #else
        execute(&r)
        #endif
        if r[7] == 1 {
            best = max(best,Int(clamping:r[5]))
            target = target >= 50 ? Int.random(in:12...36) : Int.random(in:64...88)
            info = "Попадание! +\(r[6])"
            AudioServicesPlaySystemSound(1104)
        } else {
            info = r[8] == 0 ? "Игра окончена" : "Мимо"
            UINotificationFeedbackGenerator().notificationOccurred(.warning)
        }
    }
}
