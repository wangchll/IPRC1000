import CoreAudio
import Foundation

private func blackHoleIOProc(
    _ device: AudioObjectID,
    _ now: UnsafePointer<AudioTimeStamp>,
    _ inputData: UnsafePointer<AudioBufferList>,
    _ inputTime: UnsafePointer<AudioTimeStamp>,
    _ outputData: UnsafeMutablePointer<AudioBufferList>,
    _ outputTime: UnsafePointer<AudioTimeStamp>,
    _ clientData: UnsafeMutableRawPointer?
) -> OSStatus {
    guard let clientData else { return noErr }
    Unmanaged<BlackHoleOutput>.fromOpaque(clientData).takeUnretainedValue().render(outputData)
    return noErr
}

final class FloatRingBuffer: @unchecked Sendable {
    private var storage: [Float]
    private var readIndex = 0
    private var writeIndex = 0
    private var available = 0
    private var renderedAt: UInt64 = 0
    var renderAge: TimeInterval {
        lock.lock()
        let last = renderedAt
        lock.unlock()
        guard last != 0 else { return .infinity }
        var scale = mach_timebase_info_data_t()
        mach_timebase_info(&scale)
        return Double(mach_absolute_time() - last) * Double(scale.numer) / Double(scale.denom) / 1e9
    }
    private let lock = NSLock()

    init(capacity: Int) { storage = [Float](repeating: 0, count: capacity) }

    var pendingCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return available
    }

    func write(_ values: [Float]) {
        lock.lock()
        defer { lock.unlock() }
        for value in values {
            if available == storage.count {
                readIndex = (readIndex + 1) % storage.count
                available -= 1
            }
            storage[writeIndex] = value
            writeIndex = (writeIndex + 1) % storage.count
            available += 1
        }
    }

    func reset() {
        lock.lock()
        defer { lock.unlock() }
        readIndex = 0
        writeIndex = 0
        available = 0
    }

    /// Render never waits for the producer and allocates no scratch storage.
    func render(_ outputData: UnsafeMutablePointer<AudioBufferList>) {
        let buffers = UnsafeMutableAudioBufferListPointer(outputData)
        for buffer in buffers {
            if let data = buffer.mData { memset(data, 0, Int(buffer.mDataByteSize)) }
        }
        guard lock.try() else { return }
        defer { lock.unlock() }
        let frames = buffers.reduce(Int.max) { min($0, Int($1.mDataByteSize) / (4 * max(1, Int($1.mNumberChannels)))) }
        guard !buffers.isEmpty, frames > 0, buffers[0].mData != nil else { return }
        renderedAt = mach_absolute_time()
        for frame in 0..<frames {
            let value: Float
            if available > 0 {
                value = storage[readIndex]
                readIndex = (readIndex + 1) % storage.count
                available -= 1
            } else { value = 0 }
            for buffer in buffers {
                guard let data = buffer.mData else { continue }
                let channels = Int(buffer.mNumberChannels)
                let pointer = data.assumingMemoryBound(to: Float.self)
                for channel in 0..<channels { pointer[frame * channels + channel] = value }
            }
        }
    }
}

/// Linear interpolation retains its fractional position and last sample across reports.
struct VoiceResampler {
    private var last: Float?
    private var inputCount = 0
    private var outputCount = 0

    mutating func reset() { self = Self() }

    mutating func process(_ samples: [Int16], sampleRate: Double) -> [Float] {
        guard !samples.isEmpty, sampleRate > 0 else { return [] }
        var input = samples.map { Float($0) / 32768 }
        let startIndex = inputCount - (last == nil ? 0 : 1)
        if let last { input.insert(last, at: 0) }
        inputCount += samples.count
        var output: [Float] = []
        output.reserveCapacity(Int(Double(samples.count) * sampleRate / 16000) + 1)
        while Double(outputCount) * 16000 < Double(inputCount - 1) * sampleRate {
            let position = (Double(outputCount) * 16000 - Double(startIndex) * sampleRate) / sampleRate
            let low = Int(position)
            let fraction = Float(position - Double(low))
            output.append(input[low] + (input[low + 1] - input[low]) * fraction)
            outputCount += 1
        }
        last = input.last
        return output
    }
}

final class BlackHoleOutput: @unchecked Sendable {
    private var ring = FloatRingBuffer(capacity: 9600)
    private var resampler = VoiceResampler()
    private(set) var route: (id: AudioDeviceID, uid: String)?
    private var device: AudioDeviceID = 0
    private var ioProcID: AudioDeviceIOProcID?
    private(set) var sampleRate = 48000.0

    deinit { stop() }

    func start() -> (ok: Bool, message: String) {
        route = Self.preferredDevice()
        guard let found = route?.id else {
            return (false, "未检测到 IPRC1000 Mic 或 BlackHole 2ch")
        }
        device = found
        guard let rate = Self.nominalSampleRate(of: found), rate.isFinite,
              rate >= 16000, rate <= 192000, Self.hasFloatStream(found) else {
            return (false, "虚拟麦克风输出需为 16–192 kHz、32-bit Float PCM")
        }
        guard Self.hasFloatStream(found, scope: kAudioDevicePropertyScopeInput) else {
            return (false, "设备已出现，但无法读取虚拟麦克风输入格式")
        }
        sampleRate = rate
        ring = FloatRingBuffer(capacity: Int(rate * 0.7))
        resampler.reset()
        var proc: AudioDeviceIOProcID?
        let created = AudioDeviceCreateIOProcID(
            found, blackHoleIOProc, Unmanaged.passUnretained(self).toOpaque(), &proc
        )
        guard created == noErr, let proc else {
            return (false, "无法打开虚拟麦克风输出（\(created)）")
        }
        ioProcID = proc
        let started = AudioDeviceStart(found, proc)
        guard started == noErr else {
            AudioDeviceDestroyIOProcID(found, proc)
            ioProcID = nil
            return (false, "无法启动虚拟麦克风（\(started)）")
        }
        return (true, "\(Self.property(found, kAudioObjectPropertyName) ?? "虚拟麦克风") 已就绪")
    }

    func stop() {
        guard device != 0, let ioProcID else { return }
        AudioDeviceStop(device, ioProcID)
        AudioDeviceDestroyIOProcID(device, ioProcID)
        self.ioProcID = nil
    }

    func resetAudio() {
        ring.reset()
        resampler.reset()
    }

    func enqueue16kMono(_ samples: [Int16]) {
        ring.write(resampler.process(samples, sampleRate: sampleRate))
    }

    var healthy: Bool {
        ioProcID != nil && ring.renderAge < 3 &&
            Self.nominalSampleRate(of: device) == sampleRate && Self.hasFloatStream(device)
    }

    var queuedDuration: TimeInterval { Double(ring.pendingCount) / sampleRate }

    fileprivate func render(_ outputData: UnsafeMutablePointer<AudioBufferList>) {
        ring.render(outputData)
    }

    private static func hasFloatStream(_ device: AudioDeviceID, scope: AudioObjectPropertyScope = kAudioDevicePropertyScopeOutput) -> Bool {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreamFormat,
            mScope: scope,
            mElement: kAudioObjectPropertyElementMain
        )
        var format = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, &format) == noErr else { return false }
        let channels = format.mFormatFlags & kAudioFormatFlagIsNonInterleaved != 0
            ? 1 : format.mChannelsPerFrame
        return format.mFormatID == kAudioFormatLinearPCM
            && format.mFormatFlags & kAudioFormatFlagIsFloat != 0
            && format.mFormatFlags & kAudioFormatFlagIsBigEndian == 0
            && format.mBitsPerChannel == 32 && format.mChannelsPerFrame > 0
            && format.mBytesPerFrame == 4 * channels
    }

    static func preferredDevice() -> (id: AudioDeviceID, uid: String)? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &address,
                                             0, nil, &size) == noErr else { return nil }
        var devices = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil,
                                         &size, &devices) == noErr else { return nil }
        let candidates = devices.compactMap { id in
            property(id, kAudioDevicePropertyDeviceUID).map { (id, $0) }
        }
        for uid in ["IPRC1000Mic2ch_UID", "BlackHole2ch_UID"] {
            if let match = candidates.first(where: { $0.1 == uid }) { return match }
        }
        return nil
    }

    private static func property(_ device: AudioDeviceID, _ selector: AudioObjectPropertySelector) -> String? {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let value = UnsafeMutablePointer<CFString?>.allocate(capacity: 1)
        value.initialize(to: nil)
        defer {
            value.deinitialize(count: 1)
            value.deallocate()
        }
        var size = UInt32(MemoryLayout<CFString?>.size)
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, value) == noErr,
              let name = value.pointee else { return nil }
        return name as String
    }

    private static func nominalSampleRate(of device: AudioDeviceID) -> Double? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyNominalSampleRate,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var rate = 0.0
        var size = UInt32(MemoryLayout<Double>.size)
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, &rate) == noErr else { return nil }
        return rate
    }
}
