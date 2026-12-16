import AVFoundation
import CoreAudio
import Foundation

/// Opus, as macOS makes it by itself: 20 ms a packet.
final class SoundEncoder {
    static let bitrate = 128_000
    /// Packets of silence that are still sent, so that nothing is cut off.
    private static let silentPackets = 25

    private let converter: AVAudioConverter
    private let format: AVAudioFormat
    private var silent = 0

    init?(from input: AVAudioFormat) {
        var opus = AudioStreamBasicDescription(
            mSampleRate: 48000, mFormatID: kAudioFormatOpus, mFormatFlags: 0, mBytesPerPacket: 0,
            mFramesPerPacket: 960, mBytesPerFrame: 0, mChannelsPerFrame: 2, mBitsPerChannel: 0, mReserved: 0)
        guard let format = AVAudioFormat(streamDescription: &opus),
              let converter = AVAudioConverter(from: input, to: format) else { return nil }
        converter.bitRate = Self.bitrate
        self.format = format
        self.converter = converter
    }

    /// The packets that are full now. None while the Mac is silent, which costs no data then.
    func encode(_ buffer: AVAudioPCMBuffer) -> [Data] {
        let seconds = Double(buffer.frameLength) / buffer.format.sampleRate
        let output = AVAudioCompressedBuffer(
            format: format, packetCapacity: AVAudioPacketCount(seconds * 50) + 3,
            maximumPacketSize: max(converter.maximumOutputPacketSize, 1500))
        var given = false
        var error: NSError?
        let status = converter.convert(to: output, error: &error) { _, inputStatus in
            inputStatus.pointee = given ? .noDataNow : .haveData
            defer { given = true }
            return given ? nil : buffer
        }
        guard status != .error, let descriptions = output.packetDescriptions else { return [] }
        let packets = (0..<Int(output.packetCount)).map { index -> Data in
            let packet = descriptions[index]
            return Data(bytes: output.data + Int(packet.mStartOffset), count: Int(packet.mDataByteSize))
        }
        if Self.isSilent(buffer) { silent += packets.count } else { silent = 0 }
        return silent > Self.silentPackets ? [] : packets
    }

    static func isSilent(_ buffer: AVAudioPCMBuffer) -> Bool {
        UnsafeMutableAudioBufferListPointer(buffer.mutableAudioBufferList).allSatisfy { part in
            guard let data = part.mData?.assumingMemoryBound(to: Float.self) else { return true }
            return (0..<Int(part.mDataByteSize) / 4).allSatisfy { data[$0] == 0 }
        }
    }
}

/// The tablet as a sound output of this Mac, next to speakers and earphones in
/// the Sound settings. While it is the chosen one, all sound goes to the tablet
/// and the Mac itself is silent.
///
/// No driver: the entry is an aggregate device over the built-in speaker, which
/// only gives it a clock. What the Mac plays is taken off by a tap that mutes it.
final class TabletSound {
    static let deviceUID = "com.sidescreen.app.tablet-sound"
    static let deviceName = "Tablet (Main Screen)"

    static var isSupported: Bool {
        if #available(macOS 14.2, *) { return true }
        return false
    }

    var onPacket: ((Data) -> Void)?
    /// Whether the sound goes to the tablet. On the main queue.
    var onChange: ((Bool) -> Void)?
    /// Why it does not work, or nil. On the main queue.
    var onProblem: ((String?) -> Void)?

    private let queue = DispatchQueue(label: "tabletSound")
    private let captureQueue = DispatchQueue(label: "tabletSound.capture", qos: .userInteractive)
    private let defaults = UserDefaults.standard
    private static let wishKey = "SideScreen_soundOnTablet"
    private static let otherKey = "SideScreen_soundOutputBefore"

    private var device = AudioObjectID(kAudioObjectUnknown)
    private var tap = AudioObjectID(kAudioObjectUnknown)
    private var reader = AudioObjectID(kAudioObjectUnknown)
    private var readerProc: AudioDeviceIOProcID?
    private var isListening = false
    private var isOn = false

    private static let system = AudioObjectID(kAudioObjectSystemObject)

    // MARK: - From the app

    /// A tablet that plays sound is there. Lists it, and goes on with it if it was the output before.
    func offer() {
        queue.async { [self] in
            guard Self.isSupported else { return }
            if device == kAudioObjectUnknown {
                guard createDevice() else { return }
                listen()
            }
            if defaults.bool(forKey: Self.wishKey) { choose(device) }
            defaultChanged()
        }
    }

    /// The speaker button.
    func set(onTablet: Bool) {
        queue.async { [self] in
            guard device != kAudioObjectUnknown else { return }
            if onTablet { choose(device) } else if isOn, let other = otherOutput() { choose(other) }
        }
    }

    /// Takes the tablet off the list, which gives the Mac its sound back.
    func withdraw() {
        queue.sync {
            guard device != kAudioObjectUnknown else { return }
            if isOn, let other = otherOutput() { choose(other) }
            stopCapture()
            AudioHardwareDestroyAggregateDevice(device)
            device = AudioObjectID(kAudioObjectUnknown)
            report(false)
        }
    }

    // MARK: - The entry in the list

    private func createDevice() -> Bool {
        // One that a crash left behind.
        if let old = Self.device(withUID: Self.deviceUID) { AudioHardwareDestroyAggregateDevice(old) }
        guard let clock = Self.clockUID() else { return fail("No built-in sound output found.") }
        let description: [String: Any] = [
            kAudioAggregateDeviceNameKey: Self.deviceName,
            kAudioAggregateDeviceUIDKey: Self.deviceUID,
            kAudioAggregateDeviceIsPrivateKey: false,
            kAudioAggregateDeviceMainSubDeviceKey: clock,
            kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: clock]]
        ]
        let status = AudioHardwareCreateAggregateDevice(description as CFDictionary, &device)
        guard status == noErr, device != kAudioObjectUnknown else {
            return fail("The tablet could not be listed as a sound output (\(status)).")
        }
        debugLog("Sound: listed as \"\(Self.deviceName)\"")
        return true
    }

    /// For good: it does nothing while the tablet is not on the list.
    private func listen() {
        guard !isListening else { return }
        var address = Self.defaultOutput
        isListening = AudioObjectAddPropertyListenerBlock(Self.system, &address, queue) { [weak self] _, _ in
            self?.defaultChanged()
        } == noErr
    }

    /// Someone chose an output: the speaker button, the Sound settings, or macOS for new earphones.
    private func defaultChanged() {
        guard device != kAudioObjectUnknown, let current = Self.currentOutput() else { return }
        let chosen = current == device
        if !chosen, let uid = Self.uid(of: current) { defaults.set(uid, forKey: Self.otherKey) }
        defaults.set(chosen, forKey: Self.wishKey)
        if chosen, !isOn {
            guard startCapture() else {
                stopCapture()
                // Silence on both sides helps nobody.
                if let other = otherOutput() { choose(other) }
                return
            }
        } else if !chosen {
            stopCapture()
        }
        report(chosen)
    }

    private func report(_ on: Bool) {
        if on != isOn { debugLog("Sound: \(on ? "on the tablet" : "on the Mac")") }
        isOn = on
        DispatchQueue.main.async { [weak self] in
            self?.onChange?(on)
            if on { self?.onProblem?(nil) }
        }
    }

    @discardableResult
    private func fail(_ problem: String) -> Bool {
        debugLog("Sound: \(problem)")
        DispatchQueue.main.async { [weak self] in self?.onProblem?(problem) }
        return false
    }

    private func choose(_ output: AudioObjectID) {
        var address = Self.defaultOutput
        var id = output
        let status = AudioObjectSetPropertyData(
            Self.system, &address, 0, nil, UInt32(MemoryLayout<AudioObjectID>.size), &id)
        if status != noErr { fail("The sound output could not be changed (\(status)).") }
    }

    /// What was used before the tablet, if it is still connected.
    private func otherOutput() -> AudioObjectID? {
        defaults.string(forKey: Self.otherKey).flatMap(Self.device(withUID:))
            ?? Self.clockUID().flatMap(Self.device(withUID:))
    }

    // MARK: - Taking the sound off

    private func startCapture() -> Bool {
        guard #available(macOS 14.2, *) else { return false }
        let description = CATapDescription(stereoGlobalTapButExcludeProcesses: [])
        description.name = "Main Screen"
        description.isPrivate = true
        // Only while it is read: if this app dies, the Mac is not mute.
        description.muteBehavior = .mutedWhenTapped
        var status = AudioHardwareCreateProcessTap(description, &tap)
        guard status == noErr, tap != kAudioObjectUnknown else {
            return fail("The Mac's sound cannot be read (\(status)). Allow Main Screen under Screen & System Audio Recording.")
        }
        var stream: AudioStreamBasicDescription? = Self.read(tap, kAudioTapPropertyFormat, AudioStreamBasicDescription())
        guard stream != nil, let format = AVAudioFormat(streamDescription: &stream!),
              let encoder = SoundEncoder(from: format), let clock = Self.clockUID() else {
            return fail("The Mac's sound has an unknown format.")
        }
        let reading: [String: Any] = [
            kAudioAggregateDeviceNameKey: "Main Screen sound",
            kAudioAggregateDeviceUIDKey: UUID().uuidString,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceMainSubDeviceKey: clock,
            kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: clock]],
            kAudioAggregateDeviceTapListKey: [[
                kAudioSubTapUIDKey: description.uuid.uuidString, kAudioSubTapDriftCompensationKey: true
            ]]
        ]
        status = AudioHardwareCreateAggregateDevice(reading as CFDictionary, &reader)
        guard status == noErr else { return fail("The Mac's sound cannot be read (\(status)).") }

        var heard = false
        status = AudioDeviceCreateIOProcIDWithBlock(&readerProc, reader, captureQueue) { [weak self] _, input, _, _, _ in
            // The tap comes after whatever the clock's device records.
            let parts = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))
            let count = format.isInterleaved ? 1 : Int(format.channelCount)
            guard parts.count >= count else { return }
            let list = AudioBufferList.allocate(maximumBuffers: count)
            defer { free(list.unsafeMutablePointer) }
            for index in 0..<count { list[index] = parts[parts.count - count + index] }
            guard let buffer = AVAudioPCMBuffer(pcmFormat: format, bufferListNoCopy: list.unsafePointer) else { return }
            if !heard, !SoundEncoder.isSilent(buffer) {
                heard = true
                debugLog("Sound: the first sound was read")
            }
            for packet in encoder.encode(buffer) { self?.onPacket?(packet) }
        }
        if status == noErr { status = AudioDeviceStart(reader, readerProc) }
        guard status == noErr else { return fail("The Mac's sound cannot be read (\(status)).") }
        debugLog("Sound: reading \(Int(format.sampleRate)) Hz, \(format.channelCount) channels")
        return true
    }

    private func stopCapture() {
        guard #available(macOS 14.2, *) else { return }
        if reader != kAudioObjectUnknown {
            if let readerProc {
                AudioDeviceStop(reader, readerProc)
                AudioDeviceDestroyIOProcID(reader, readerProc)
            }
            AudioHardwareDestroyAggregateDevice(reader)
        }
        if tap != kAudioObjectUnknown { AudioHardwareDestroyProcessTap(tap) }
        readerProc = nil
        reader = AudioObjectID(kAudioObjectUnknown)
        tap = AudioObjectID(kAudioObjectUnknown)
    }

    // MARK: - Core Audio

    private static let defaultOutput = AudioObjectPropertyAddress(
        mSelector: kAudioHardwarePropertyDefaultOutputDevice,
        mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)

    private static func read<T>(
        _ object: AudioObjectID, _ selector: AudioObjectPropertySelector, _ empty: T,
        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal
    ) -> T? {
        var address = AudioObjectPropertyAddress(
            mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
        var value = empty
        var size = UInt32(MemoryLayout<T>.size)
        let status = withUnsafeMutablePointer(to: &value) {
            AudioObjectGetPropertyData(object, &address, 0, nil, &size, $0)
        }
        return status == noErr ? value : nil
    }

    static func currentOutput() -> AudioObjectID? {
        read(system, kAudioHardwarePropertyDefaultOutputDevice, AudioObjectID(kAudioObjectUnknown))
    }

    private static func devices() -> [AudioObjectID] {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var size = UInt32(0)
        guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr else { return [] }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(system, &address, 0, nil, &size, &ids) == noErr else { return [] }
        return ids
    }

    static func uid(of device: AudioObjectID) -> String? {
        let name: Unmanaged<CFString>?? = read(device, kAudioDevicePropertyDeviceUID, nil)
        return (name ?? nil)?.takeRetainedValue() as String?
    }

    private static func device(withUID uid: String) -> AudioObjectID? {
        devices().first { Self.uid(of: $0) == uid }
    }

    /// The built-in output. Never earphones: those come and go.
    private static func clockUID() -> String? {
        devices().first { device in
            let transport: UInt32? = read(device, kAudioDevicePropertyTransportType, 0)
            let streams: UInt32 = {
                var address = AudioObjectPropertyAddress(
                    mSelector: kAudioDevicePropertyStreams,
                    mScope: kAudioObjectPropertyScopeOutput, mElement: kAudioObjectPropertyElementMain)
                var size = UInt32(0)
                return AudioObjectGetPropertyDataSize(device, &address, 0, nil, &size) == noErr ? size : 0
            }()
            return transport == kAudioDeviceTransportTypeBuiltIn && streams > 0
        }.flatMap(uid(of:))
    }
}
