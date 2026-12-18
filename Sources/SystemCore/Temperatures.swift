import Foundation
import Darwin

public struct TemperatureReading: Identifiable, Codable, Sendable {
    public let id: String
    public let title: String
    public let celsius: Double?
    public let sensorCount: Int
    public let detail: String
}
public enum TemperatureCatalog {
    public static func chipName() -> String {
        var size = 0
        guard sysctlbyname("machdep.cpu.brand_string", nil, &size, nil, 0) == 0, size > 0 else { return "Unknown" }
        var bytes = [CChar](repeating: 0, count: size)
        guard sysctlbyname("machdep.cpu.brand_string", &bytes, &size, nil, 0) == 0 else { return "Unknown" }
        return String(cString: bytes)
    }
    public static func sample(chip: String, read: (String) -> Double?) -> [TemperatureReading] {
        let m4 = chip.contains("Apple M4")
        let m6 = chip == "Apple M6"
        let proGPU = chip.contains("Pro") || chip.contains("Max")
        let m4GPU = (proGPU ? ["Tg1U", "Tg1k"] : ["Tg0G", "Tg0H"]) + ["Tg0K", "Tg0L", "Tg0d", "Tg0e", "Tg0j", "Tg0k"]
        // Mac mini M6 (Mac18,5): independently read on this model. Component
        // identities follow exelban/stats; Apple does not publish SMC key maps.
        let m6CPU = ["Tp0j", "Tp0g", "Tp09", "Tp07", "Tp0m", "Tp0L", "Tp0I", "Tp0d",
                     "Tp0E", "Tp0G", "Tp0b", "Tp05", "Te07", "Te08", "Te09"]
        let m6GPU = ["Tg1e", "Tg0d", "Tg0c", "Tg0b", "Tg1c", "Tg1d",
                     "Tg07", "Tg1f", "Tg09", "Tg0a", "Tg1g", "Tg1h"]
        // Sensor identities are model-specific. Never infer component names just
        // from a T-prefixed key, and never reuse a CPU sensor as another component.
        var groups: [(String, String, [String], String)] = [
            ("cpu", "CPU", m6 ? m6CPU : m4 ? ["Te05", "Te0S", "Te09", "Te0H", "Tp01", "Tp05", "Tp09", "Tp0D", "Tp0V", "Tp0Y", "Tp0b", "Tp0e"] : ["TC0P"], "Максимум доступных датчиков CPU"),
            ("gpu", "GPU", m6 ? m6GPU : m4 ? m4GPU : ["TG0P"], "Максимум доступных датчиков GPU"),
            ("memory", "RAM", m4 ? ["Tm0p", "Tm1p", "Tm2p"] : [], "Температура рядом с памятью, максимум датчиков proximity"),
            ("ssd", "SSD", ["TH0x"], "Датчик NAND внутреннего накопителя"),
            ("battery", "Батарея", ["TB1T", "TB2T"], "Максимум доступных датчиков батареи")
        ]
        if m6 {
            groups.insert(("power", "Питание", ["TCMb", "TVD0"],
                           "Датчики узла питания рядом с SoC; идентификация предварительная"), at: 3)
        }
        return groups.map { id, title, keys, detail in
            let values = keys.compactMap(read).filter { $0.isFinite && $0 > 0 && $0 < 130 }
            return TemperatureReading(id: id, title: title, celsius: values.max(), sensorCount: values.count, detail: detail)
        }
    }
}
