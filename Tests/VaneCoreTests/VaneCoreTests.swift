import XCTest
@testable import VaneCore

final class VaneCoreTests: XCTestCase {
    func testRingBufferAppendAndWrap() {
        var ring = RingBuffer<Float>(capacity: 4)
        XCTAssertTrue(ring.isEmpty)
        XCTAssertEqual(ring.count, 0)
        XCTAssertNil(ring.latest)

        ring.append(10)
        ring.append(20)
        ring.append(30)
        XCTAssertEqual(ring.count, 3)
        XCTAssertEqual(ring.toArray(), [10, 20, 30])
        XCTAssertEqual(ring.latest, 30)
        XCTAssertEqual(ring.oldest, 10)

        ring.append(40)
        XCTAssertTrue(ring.isFull)
        XCTAssertEqual(ring.toArray(), [10, 20, 30, 40])

        ring.append(50)
        ring.append(60)
        XCTAssertEqual(ring.count, 4)
        XCTAssertEqual(ring.toArray(), [30, 40, 50, 60])
        XCTAssertEqual(ring[0], 30)
        XCTAssertEqual(ring[3], 60)
        XCTAssertEqual(ring.latest, 60)
        XCTAssertEqual(ring.minValue, 30)
        XCTAssertEqual(ring.maxValue, 60)

        var scratch: [Float] = []
        scratch.reserveCapacity(8)
        ring.copyValues(into: &scratch)
        XCTAssertEqual(scratch, [30, 40, 50, 60])

        ring.reset()
        XCTAssertTrue(ring.isEmpty)
        XCTAssertEqual(ring.count, 0)
        XCTAssertNil(ring.latest)
    }

    func testSettingsRequiredIdleMetricMask() {
        var settings = VaneSettings.default
        XCTAssertEqual(settings.requiredIdleMetricMask, [.cpuSummary, .memory])
        XCTAssertFalse(settings.requiredIdleMetricMask.contains(.cpuPerCore))
        XCTAssertFalse(settings.requiredIdleMetricMask.contains(.processes))
        XCTAssertFalse(settings.requiredIdleMetricMask.contains(.bluetooth))
        XCTAssertFalse(settings.requiredIdleMetricMask.contains(.networkDetails))

        settings.showGPU = true
        settings.showTemperature = true
        settings.showFanRPM = true
        settings.showNetwork = true
        settings.showBattery = true
        XCTAssertEqual(
            settings.requiredIdleMetricMask,
            [.cpuSummary, .gpu, .memory, .thermals, .fans, .network, .battery]
        )
    }
}
