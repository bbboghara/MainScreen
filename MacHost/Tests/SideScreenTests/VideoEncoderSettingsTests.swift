import XCTest
import CoreMedia
import CoreVideo
import VideoToolbox
@testable import SideScreen

/// Changing the bitrate while streaming rebuilt the compression session on the
/// main thread under frames being encoded on the capture queue. VideoToolbox
/// reported -12903 (invalid session), its encoder service hung, and the app froze.
final class VideoEncoderSettingsTests: XCTestCase {
    private func makeEncoder() throws -> VideoEncoder {
        let encoder = VideoEncoder(width: 640, height: 400, codec: .hevc, bitrateMbps: 20, quality: "high", frameRate: 120)
        guard encoder.hasSession else {
            throw XCTSkip("No hardware HEVC encoder on this machine")
        }
        return encoder
    }

    /// The app only prefers hardware, so a session alone does not show that there
    /// is any. Virtual Macs have none, and there no frame comes out in time.
    private func requireHardwareEncoder() throws {
        var session: VTCompressionSession?
        let status = VTCompressionSessionCreate(
            allocator: nil, width: 640, height: 400, codecType: kCMVideoCodecType_HEVC,
            encoderSpecification: [
                kVTVideoEncoderSpecification_RequireHardwareAcceleratedVideoEncoder: true
            ] as CFDictionary,
            imageBufferAttributes: nil, compressedDataAllocator: nil,
            outputCallback: nil, refcon: nil, compressionSessionOut: &session)
        if let session = session { VTCompressionSessionInvalidate(session) }
        try XCTSkipIf(status != noErr, "No hardware HEVC encoder on this machine (\(status))")
    }

    private func makeFrame() -> CVPixelBuffer {
        var buffer: CVPixelBuffer?
        let attrs: [String: Any] = [kCVPixelBufferIOSurfacePropertiesKey as String: [:] as [String: Any]]
        CVPixelBufferCreate(kCFAllocatorDefault, 640, 400, kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
                            attrs as CFDictionary, &buffer)
        return buffer!
    }

    private func pts(_ frame: Int) -> CMTime {
        CMTime(value: CMTimeValue(frame), timescale: 120)
    }

    func testSliderDragWhileStreamingKeepsEncoding() throws {
        try requireHardwareEncoder()
        let encoder = try makeEncoder()
        let frame = makeFrame()
        let outputs = OutputCounter()
        encoder.onEncodedFrame = { _, _, _ in outputs.increment() }

        let streaming = expectation(description: "frames keep flowing")
        let captureQueue = DispatchQueue(label: "test.capture", qos: .userInteractive)
        captureQueue.async {
            for i in 0..<240 {
                encoder.encode(pixelBuffer: frame, presentationTimeStamp: self.pts(i))
                usleep(2_000)
            }
            streaming.fulfill()
        }

        // A slider drag: many steps, a few quality changes, from another thread.
        for step in 0..<200 {
            encoder.updateSettings(bitrateMbps: 1000 + step * 20, quality: step % 50 == 49 ? "medium" : "high", gamingBoost: false, frameRate: 120)
            usleep(500)
        }

        wait(for: [streaming], timeout: 20)

        // Frames encoded after the drag still come out.
        let before = outputs.value
        for i in 240..<270 {
            encoder.encode(pixelBuffer: frame, presentationTimeStamp: pts(i))
        }
        let after = expectation(description: "output after the drag")
        DispatchQueue.global().async {
            for _ in 0..<200 where outputs.value <= before { usleep(10_000) }
            after.fulfill()
        }
        wait(for: [after], timeout: 5)
        XCTAssertGreaterThan(outputs.value, before)
        XCTAssertTrue(encoder.hasSession)
    }

    func testUpdateSettingsReturnsWithoutWaitingForTheEncoder() throws {
        let encoder = try makeEncoder()
        let start = Date()
        for step in 0..<1000 {
            encoder.updateSettings(bitrateMbps: 100 + step, quality: "high", gamingBoost: false, frameRate: 120)
        }
        XCTAssertLessThan(Date().timeIntervalSince(start), 0.5)
    }

    /// The setting had no effect at all: the encoder put out the same at any value.
    func testTheBitrateIsKept() throws {
        try requireHardwareEncoder()
        func mbps(limit: Int, quality: String = "high", loweredFrom first: Int? = nil) -> Double {
            let encoder = VideoEncoder(width: 1280, height: 800, bitrateMbps: first ?? limit, quality: quality, frameRate: 60)
            let bytes = OutputCounter()
            var frame = 0
            func run(_ count: Int) {
                for _ in 0..<count {
                    encoder.encode(pixelBuffer: noise(seed: UInt32(frame)), presentationTimeStamp: CMTime(value: CMTimeValue(frame), timescale: 60))
                    frame += 1
                    usleep(8_000)
                }
                usleep(300_000)
            }
            if first != nil {
                run(60)
                encoder.updateSettings(bitrateMbps: limit, quality: "high", gamingBoost: false, frameRate: 60)
                run(30)
            }
            encoder.onEncodedFrame = { data, _, _ in bytes.add(data.count) }
            run(180)
            return Double(bytes.value) * 8 / 3 / 1_000_000
        }
        XCTAssertLessThan(mbps(limit: 10), 15)
        XCTAssertLessThan(mbps(limit: 10, loweredFrom: 100), 15)
        XCTAssertGreaterThan(mbps(limit: 60), 25)
        // With a bitrate limit the encoder ignored this one.
        XCTAssertLessThan(mbps(limit: 1000, quality: "ultralow") * 1.5, mbps(limit: 1000, quality: "high"))
    }

    private func noise(seed: UInt32) -> CVPixelBuffer {
        var buffer: CVPixelBuffer?
        CVPixelBufferCreate(
            nil, 1280, 800, kCVPixelFormatType_32BGRA,
            [kCVPixelBufferIOSurfacePropertiesKey as String: [:] as [String: Any]] as CFDictionary, &buffer)
        CVPixelBufferLockBaseAddress(buffer!, [])
        let row = CVPixelBufferGetBytesPerRow(buffer!) / 4
        let pixels = CVPixelBufferGetBaseAddress(buffer!)!.assumingMemoryBound(to: UInt32.self)
        for y in 0..<800 {
            for x in 0..<1280 {
                let cell = (UInt32(x) &+ seed &* 9) / 4 &* 73_856_093 ^ (UInt32(y) &+ seed &* 5) / 4 &* 19_349_663
                pixels[y * row + x] = cell &* 2_654_435_761 | 0xFF00_0000
            }
        }
        CVPixelBufferUnlockBaseAddress(buffer!, [])
        return buffer!
    }

    // MARK: - Average bitrate value

    func testBitrateIsCappedAtWhatVideoToolboxAccepts() {
        // 5000 Mbps (slider maximum) used to wrap to 705 Mbps; 2148-4294 were rejected.
        XCTAssertEqual(VideoEncoder.averageBitRateBps(bitrateMbps: 5000), Int(Int32.max))
        XCTAssertEqual(VideoEncoder.averageBitRateBps(bitrateMbps: 3000), Int(Int32.max))
        XCTAssertEqual(VideoEncoder.averageBitRateBps(bitrateMbps: 2147), 2_147_000_000)
    }

    func testBitrateBelowTheCapIsUnchanged() {
        XCTAssertEqual(VideoEncoder.averageBitRateBps(bitrateMbps: 1540), 1_540_000_000)
        XCTAssertEqual(VideoEncoder.averageBitRateBps(bitrateMbps: 5), 5_000_000, "a slow link gets what was set")
    }
}

private final class OutputCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0

    var value: Int {
        lock.lock(); defer { lock.unlock() }
        return count
    }

    func add(_ amount: Int) {
        lock.lock(); count += amount; lock.unlock()
    }

    func increment() {
        lock.lock(); count += 1; lock.unlock()
    }
}
