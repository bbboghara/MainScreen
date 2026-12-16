import AVFoundation
import XCTest
@testable import SideScreen

final class SoundEncoderTests: XCTestCase {
    private func tone(_ format: AVAudioFormat, frames: Int, from start: Int, volume: Float) -> AVAudioPCMBuffer {
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames))!
        buffer.frameLength = AVAudioFrameCount(frames)
        let list = UnsafeMutableAudioBufferListPointer(buffer.mutableAudioBufferList)
        let channels = Int(format.channelCount)
        for frame in 0..<frames {
            let value = volume * Float(sin(Double(start + frame) * 2 * .pi * 440 / format.sampleRate))
            for channel in 0..<channels {
                if format.isInterleaved {
                    list[0].mData!.assumingMemoryBound(to: Float.self)[frame * channels + channel] = value
                } else {
                    list[channel].mData!.assumingMemoryBound(to: Float.self)[frame] = value
                }
            }
        }
        return buffer
    }

    /// 10 s in the pieces Core Audio hands over.
    private func encode(_ format: AVAudioFormat, volume: Float, with encoder: SoundEncoder) -> [Data] {
        stride(from: 0, to: Int(format.sampleRate) * 10, by: 512).flatMap {
            encoder.encode(tone(format, frames: 512, from: $0, volume: volume))
        }
    }

    func testFiftyPacketsASecondAtAnyRate() throws {
        for (rate, interleaved) in [(48000.0, true), (48000, false), (44100, true), (96000, false)] {
            let format = AVAudioFormat(
                commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 2, interleaved: interleaved)!
            let packets = encode(format, volume: 0.3, with: try XCTUnwrap(SoundEncoder(from: format)))
            XCTAssertGreaterThan(packets.count, 495, "\(rate)")
            XCTAssertLessThan(packets.count, 502, "\(rate)")
            let kilobits = packets.reduce(0) { $0 + $1.count } * 8 / 10_000
            XCTAssertLessThan(kilobits, 180, "\(rate)")
        }
    }

    func testSilenceCostsNothing() throws {
        let format = AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 2)!
        let encoder = try XCTUnwrap(SoundEncoder(from: format))
        XCTAssertLessThan(encode(format, volume: 0, with: encoder).count, 30)
        XCTAssertGreaterThan(encode(format, volume: 0.3, with: encoder).count, 495, "and it comes back")
    }
}
