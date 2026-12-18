import XCTest
@testable import SystemCore
private final class FakeFans: FanHardware {
    var restores = 0
    var writes: [(Int, Double)] = []
    var partialRestores: [Int] = []
    var fanCount = 1
    var cpu: Double? = 50
    var gpu: Double? = 50
    var power: Double? = 50
    var failWrite = false
    var failRestore = false
    func snapshot() -> ThermalReading {
        ThermalReading(fans: (0..<fanCount).map { FanReading(id: $0, current: 3000, minimum: 1200, maximum: 6000, target: nil, manual: false) }, temperature: cpu, temperatures: [
            TemperatureReading(id: "cpu", title: "CPU", celsius: cpu, sensorCount: cpu == nil ? 0 : 1, detail: ""),
            TemperatureReading(id: "gpu", title: "GPU", celsius: gpu, sensorCount: gpu == nil ? 0 : 1, detail: ""),
            TemperatureReading(id: "power", title: "Power", celsius: power, sensorCount: power == nil ? 0 : 1, detail: "")
        ], error: nil)
    }
    func setManual(id: Int, rpm: Double) throws {
        writes.append((id, rpm))
        if failWrite { throw HardwareError.unavailable }
    }
    func restoreAutomatic(id: Int) throws { partialRestores.append(id) }
    func restoreAutomatic() throws {
        restores += 1
        if failRestore { throw HardwareError.unavailable }
    }
}
final class FanControllerTests: XCTestCase {
    func testServiceRemovalRequiresCompleteAutoReadbackAndNoJournal() {
        let auto = FakeFans().snapshot()
        func safe(_ reading: ThermalReading = auto, count: Int? = 1,
                  ftst: Double? = nil, journal: Bool = false) -> Bool {
            FanPolicy.confirmedAutomaticForServiceRemoval(reading,
                reportedFanCount: count, ftst: ftst, recoveryJournalExists: journal)
        }
        XCTAssertTrue(safe())
        XCTAssertFalse(safe(count: nil))
        XCTAssertFalse(safe(count: 2))
        XCTAssertFalse(safe(ftst: 1))
        XCTAssertFalse(safe(journal: true))
        for mode: Bool? in [true, nil] {
            let fan = auto.fans[0]
            let changed = FanReading(id: fan.id, current: fan.current,
                minimum: fan.minimum, maximum: fan.maximum, target: fan.target, manual: mode)
            XCTAssertFalse(safe(ThermalReading(fans: [changed], temperature: auto.temperature,
                temperatures: auto.temperatures, error: nil)))
        }
        XCTAssertFalse(safe(ThermalReading(fans: auto.fans, temperature: auto.temperature,
            temperatures: auto.temperatures, error: "missing fan")))
    }
    func testCoolSensorsWithSeriousSystemStateReportSystemRestriction() throws {
        let hardware = FakeFans(); hardware.cpu = 60; hardware.gpu = 59
        var state = 2
        let controller = FanController(hardware: hardware, thermal: { state })
        XCTAssertThrowsError(try controller.manual(fraction: 1, owner: "a")) { error in
            XCTAssertTrue(error.localizedDescription.contains("serious"))
        }
        XCTAssertTrue(hardware.writes.isEmpty)
        state = 0
        try controller.manual(fraction: 1, owner: "a")
        XCTAssertEqual(hardware.writes.last?.1, 6000)
    }
    func testStopUsesZeroTargetAndKeepsOtherFanIndependent() throws {
        let hardware = FakeFans(); hardware.fanCount = 2
        let controller = FanController(hardware: hardware, thermal: { 0 })
        try controller.manualRPM(rpm: 0, owner: "a", fanID: 0)
        XCTAssertEqual(hardware.writes.count, 1)
        XCTAssertEqual(hardware.writes.first?.0, 0)
        XCTAssertEqual(hardware.writes.first?.1, 0)
        XCTAssertTrue(controller.active)
        hardware.cpu = 95
        try controller.tick()
        XCTAssertFalse(controller.active)
        XCTAssertEqual(hardware.restores, 1)
    }
    func testStopSyncAndHotStopRejection() throws {
        let hardware = FakeFans(); hardware.fanCount = 2
        let controller = FanController(hardware: hardware, thermal: { 0 })
        try controller.manualRPM(rpm: 0, owner: "a")
        XCTAssertEqual(hardware.writes.map(\.0), [0, 1])
        XCTAssertTrue(hardware.writes.allSatisfy { $0.1 == 0 })
        try controller.restore()
        hardware.gpu = 95
        XCTAssertThrowsError(try controller.manualRPM(rpm: 0, owner: "a"))
        XCTAssertEqual(hardware.writes.count, 2)
    }
    func testArbitraryRPMBelowReportedMinimumAndCurrentIsAvailable() throws {
        let hardware = FakeFans()
        let controller = FanController(hardware: hardware, thermal: { 0 })
        try controller.manual(fraction: 0, owner: "a")
        XCTAssertEqual(hardware.writes.last?.1, 0)
        try controller.manualRPM(rpm: 700, owner: "a")
        XCTAssertEqual(hardware.writes.last?.1, 700)
        try controller.manualRPM(rpm: 1200, owner: "a")
        XCTAssertEqual(hardware.writes.last?.1, 1200)
    }
    func testHotCPURejectsManualWhileSystemStateIsNominal() {
        let hardware = FakeFans(); hardware.cpu = 95
        let controller = FanController(hardware: hardware, thermal: { 0 })
        XCTAssertThrowsError(try controller.manual(fraction: 0, owner: "a"))
        XCTAssertTrue(hardware.writes.isEmpty)
    }
    func testMissingRequiredSensorBlocksManualAndRestoresActiveSession() throws {
        let hardware = FakeFans()
        let controller = FanController(hardware: hardware, thermal: { 0 })
        try controller.manual(fraction: 0.5, owner: "a")
        hardware.cpu = nil
        try controller.tick()
        XCTAssertFalse(controller.active)
        XCTAssertEqual(hardware.restores, 1)
        XCTAssertThrowsError(try controller.manual(fraction: 0.5, owner: "a")) { error in
            XCTAssertTrue(error.localizedDescription.contains("датчики CPU/GPU"))
        }
        XCTAssertEqual(hardware.writes.count, 1)
    }
    func testHotPowerSensorRejectsManualAndTriggersRecovery() throws {
        let hardware = FakeFans(); hardware.power = 95
        let controller = FanController(hardware: hardware, thermal: { 0 })
        XCTAssertThrowsError(try controller.manual(fraction: 0.5, owner: "a"))
        XCTAssertTrue(hardware.writes.isEmpty)
        hardware.power = 60
        try controller.manual(fraction: 0.5, owner: "a")
        hardware.power = 95
        XCTAssertThrowsError(try controller.renew(owner: "a"))
        XCTAssertFalse(controller.active)
        XCTAssertEqual(hardware.restores, 1)
    }
    func testHotGPURestoresManualFromWatchdogAndRenewal() throws {
        for renew in [false, true] {
            let hardware = FakeFans(); hardware.gpu = 94
            let controller = FanController(hardware: hardware, thermal: { 0 })
            try controller.manual(fraction: 0.5, owner: "a")
            hardware.gpu = 95
            if renew { XCTAssertThrowsError(try controller.renew(owner: "a")) }
            else { try controller.tick() }
            XCTAssertFalse(controller.active)
            XCTAssertEqual(hardware.restores, 1)
        }
    }
    func testExpiredLeaseActuallyRestoresHardware() throws {
        let hardware = FakeFans(); var time = 0.0
        let controller = FanController(hardware: hardware, clock: { time }, thermal: { 0 })
        try controller.manual(fraction: 0.5, owner: "a")
        XCTAssertEqual(hardware.writes.first?.1, 3000)
        time = 11; try controller.tick(); XCTAssertEqual(hardware.restores, 0)
        time = 12; try controller.tick(); XCTAssertEqual(hardware.restores, 1)
        XCTAssertFalse(controller.active)
    }
    func testOnlyOwnerCanRenewAndDisconnectRestores() throws {
        let hardware = FakeFans()
        let controller = FanController(hardware: hardware, thermal: { 0 })
        try controller.manual(fraction: 0, owner: "a")
        XCTAssertThrowsError(try controller.renew(owner: "b"))
        XCTAssertThrowsError(try controller.manual(fraction: 1, owner: "b"))
        try controller.release(owner: "b"); XCTAssertTrue(controller.active)
        try controller.release(owner: "a"); XCTAssertEqual(hardware.restores, 1)
    }
    func testFailedWriteRestoresAndFailedRestoreIsRetried() throws {
        let hardware = FakeFans(); hardware.failWrite = true; hardware.failRestore = true
        let controller = FanController(hardware: hardware, thermal: { 0 })
        XCTAssertThrowsError(try controller.manual(fraction: 0.5, owner: "a"))
        XCTAssertTrue(controller.active)
        hardware.failRestore = false
        try controller.tick(); XCTAssertFalse(controller.active)
        XCTAssertEqual(hardware.restores, 2)
    }
    func testThermalEmergencyAndCrashRecovery() throws {
        let hardware = FakeFans(); var state = 0
        let controller = FanController(hardware: hardware, thermal: { state })
        try controller.manual(fraction: 0.5, owner: "a")
        state = 2; try controller.tick(); XCTAssertFalse(controller.active)
        let recovery = FanController(hardware: hardware, recoveryNeeded: true, thermal: { 0 })
        try recovery.tick(); XCTAssertEqual(hardware.restores, 2)
    }
    func testJournalFailurePreventsAnyHardwareWrite() {
        let hardware = FakeFans()
        let controller = FanController(hardware: hardware, thermal: { 0 }, markActive: { throw HardwareError.unavailable })
        XCTAssertThrowsError(try controller.manual(fraction: 0.5, owner: "a"))
        XCTAssertTrue(hardware.writes.isEmpty)
    }
    func testIndependentFansAndPartialAutomaticKeepOtherFanOwned() throws {
        let hardware = FakeFans(); hardware.fanCount = 2
        let controller = FanController(hardware: hardware, thermal: { 0 })
        try controller.manual(fraction: 0.4, owner: "a", fanID: 0)
        XCTAssertEqual(hardware.writes.map(\.0), [0])
        try controller.manual(fraction: 0.7, owner: "a", fanID: 1)
        XCTAssertEqual(hardware.writes.map(\.0), [0, 1])
        try controller.automatic(fanID: 0, owner: "a")
        XCTAssertEqual(hardware.partialRestores, [0]); XCTAssertTrue(controller.active)
        XCTAssertEqual(hardware.restores, 0)
        try controller.automatic(fanID: 1, owner: "a")
        XCTAssertFalse(controller.active); XCTAssertEqual(hardware.restores, 1)
    }
    func testSyncWritesBothFansAndUnknownFanIsRejected() throws {
        let hardware = FakeFans(); hardware.fanCount = 2
        let controller = FanController(hardware: hardware, thermal: { 0 })
        XCTAssertThrowsError(try controller.manual(fraction: 0.5, owner: "a", fanID: 9))
        XCTAssertTrue(hardware.writes.isEmpty)
        try controller.manual(fraction: 0.5, owner: "a")
        XCTAssertEqual(hardware.writes.map(\.0), [0, 1])
    }

    func testExactRPMIsPreservedThroughControllerAndValidatedBeforeWrites() throws {
        let hardware = FakeFans(); hardware.fanCount = 2
        let controller = FanController(hardware: hardware, thermal: { 0 })
        XCTAssertThrowsError(try controller.manualRPM(rpm: -1, owner: "a"))
        XCTAssertTrue(hardware.writes.isEmpty)
        try controller.manualRPM(rpm: 4567, owner: "a", fanID: 1)
        XCTAssertEqual(hardware.writes.first?.0, 1)
        XCTAssertEqual(hardware.writes.first?.1, 4567)
        try controller.release(owner: "a")
        XCTAssertEqual(hardware.restores, 1)
    }

}
