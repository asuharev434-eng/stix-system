import Foundation
import SystemCore
if let keyIndex = CommandLine.arguments.firstIndex(of: "--read-smc-keys") {
    let keys = Array(CommandLine.arguments.dropFirst(keyIndex + 1))
    guard !keys.isEmpty, keys.allSatisfy({ $0.utf8.count == 4 }) else {
        fputs("Pass one or more four-character SMC keys after --read-smc-keys.\n", stderr)
        exit(2)
    }
    let smc = SMC()
    for key in keys {
        print("\(key)=\(smc.read(key).map(String.init(describing:)) ?? "unavailable")")
    }
    exit(0)
}
let sampler = MetricsSampler()
_ = sampler.sample()
Thread.sleep(forTimeInterval: 1)
let encoder = JSONEncoder()
encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
print(String(decoding: try encoder.encode(sampler.sample()), as: UTF8.self))
let smc = SMC()
print(String(decoding: try encoder.encode(smc.snapshot()), as: UTF8.self))
for key in ["Ftst", "F0Md", "F0md", "F1Md", "F1md", "F0Tg", "F1Tg"] { print("\(key)=\(smc.read(key).map(String.init(describing:)) ?? "unavailable")") }
