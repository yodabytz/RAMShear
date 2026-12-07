import XCTest
import Darwin
@testable import MemoryCore

final class NativeMemoryCleanerTests: XCTestCase {
    func testDiscardsRealVolatileCacheWithoutAdministratorAccess() throws {
        // A small, explicitly disposable fixture; never fills memory or creates
        // pressure to provoke reclamation. The backend allocates nothing.
        let size: mach_vm_size_t = 16 * 1024 * 1024
        var address: mach_vm_address_t = 0
        XCTAssertEqual(mach_vm_allocate(mach_task_self_, &address, size,
                                      VM_FLAGS_ANYWHERE | VM_FLAGS_PURGABLE), KERN_SUCCESS)
        guard address != 0, let pointer = UnsafeMutableRawPointer(bitPattern: UInt(address)) else { return XCTFail("Could not allocate test cache") }
        defer { mach_vm_deallocate(mach_task_self_, address, size) }
        memset(pointer, 0x5a, Int(size))
        var state: Int32 = VM_PURGABLE_VOLATILE
        XCTAssertEqual(mach_vm_purgable_control(mach_task_self_, address, VM_PURGABLE_SET_STATE, &state), KERN_SUCCESS)
        try NativeMemoryCleaner.reclaim()
        var returnedState: Int32 = VM_PURGABLE_NONVOLATILE
        XCTAssertEqual(mach_vm_purgable_control(mach_task_self_, address, VM_PURGABLE_SET_STATE, &returnedState), KERN_SUCCESS)
        XCTAssertEqual(returnedState & VM_PURGABLE_STATE_MASK, VM_PURGABLE_EMPTY)
    }
    func testLegacyThresholdOnlyTriggerStillRequiresElevatedPressure() {
        let now = Date()
        let sample = MemorySnapshot(total: 100, free: 5, speculative: 0,
                                    fileBacked: 5, purgeable: 0, compressed: 10,
                                    swap: 0, pressure: .normal)
        XCTAssertLessThan(sample.availableFraction, 0.15)
        let freeOnly = CleaningPolicy(trigger: .availableOnly)
        XCTAssertFalse(freeOnly.shouldClean(snapshot: sample, now: now,
            conditionSince: now.addingTimeInterval(-31), lastAttempt: nil, busy: false))
        XCTAssertFalse(CleaningPolicy(trigger: .pressureAndAvailable).shouldClean(snapshot: sample, now: now,
            conditionSince: now.addingTimeInterval(-31), lastAttempt: nil, busy: false))
    }
    func testLowFreePagesDoNotTriggerWhenAvailableMemoryIsHealthy() {
        let now = Date()
        let sample = MemorySnapshot(total: 100, free: 5, speculative: 0,
                                    fileBacked: 60, purgeable: 10, compressed: 10,
                                    swap: 0, pressure: .warning)
        XCTAssertFalse(CleaningPolicy().shouldClean(snapshot: sample, now: now,
            conditionSince: now.addingTimeInterval(-31), lastAttempt: nil, busy: false))
    }
}
