// SPDX-License-Identifier: GPL-3.0-only
// Core Audio tap design and modifications, 2026-12-26. See NOTICE.md.
import Accelerate
import CoreAudio
import Foundation
import Synchronization

/// The audio callback packs six bands, bass first, into one atomic value.
final class SpectrumAnalyzer: @unchecked Sendable {
    static let count = 2048
    private let attack: Float
    private let release: Float
    private let fft: FFTSetup
    private let window: [Float]
    private let bins: [Range<Int>]
    private var samples = [Float](repeating: 0, count: count)
    private var real = [Float](repeating: 0, count: count / 2)
    private var imag = [Float](repeating: 0, count: count / 2)
    private var powers = [Float](repeating: 0, count: count / 2)
    private var filled = 0
    private var smooth = SIMD8<Float>.zero
    private let output: SpectrumOutput

    init?(rate: Double, output: SpectrumOutput) {
        guard rate.isFinite, (8_000...384_000).contains(rate),
              let fft = vDSP_create_fftsetup(11, FFTRadix(kFFTRadix2)) else { return nil }
        let dt = Float(Self.count) / Float(rate)
        attack = 1 - expf(-dt / 0.090)
        release = 1 - expf(-dt / 0.205)
        self.fft = fft
        self.output = output
        window = vDSP.window(ofType: Float.self, usingSequence: .hanningDenormalized,
                             count: Self.count, isHalfWindow: false)
        let edges = [40, 160, 400, 1_000, 2_500, 6_000, 16_000].map {
            min(Self.count / 2, max(1, Int(ceil(Double($0 * Self.count) / rate))))
        }
        bins = (0..<6).map { edges[$0]..<edges[$0 + 1] }
    }

    deinit { vDSP_destroy_fftsetup(fft) }

    // No dispatch, locks, growing arrays, or I/O on the real-time thread.
    func ingest(_ input: UnsafePointer<Float>, count: Int) {
        var offset = 0
        while offset < count {
            let n = min(Self.count - filled, count - offset)
            samples.withUnsafeMutableBufferPointer {
                $0.baseAddress!.advanced(by: filled).update(from: input.advanced(by: offset), count: n)
            }
            offset += n
            filled += n
            if filled == Self.count {
                analyze()
                filled = 0
            }
        }
    }

    private func analyze() {
        let half = vDSP_Length(Self.count / 2)
        samples.withUnsafeMutableBufferPointer { data in
            let ptr = data.baseAddress!
            vDSP_vmul(ptr, 1, window, 1, ptr, 1, half * 2)
            real.withUnsafeMutableBufferPointer { r in
                imag.withUnsafeMutableBufferPointer { i in
                    var split = DSPSplitComplex(realp: r.baseAddress!, imagp: i.baseAddress!)
                    ptr.withMemoryRebound(to: DSPComplex.self, capacity: Int(half)) {
                        vDSP_ctoz($0, 2, &split, 1, half)
                    }
                    vDSP_fft_zrip(fft, &split, 1, 11, FFTDirection(FFT_FORWARD))
                    vDSP_zvmags(&split, 1, &powers, 1, half)
                }
            }
        }
        var packed: UInt64 = 0
        for band in 0..<6 {
            var power: Float = 0
            for index in bins[band] { power += powers[index] }
            let db = 10 * log10f(max(1e-12, power / Float(Self.count * Self.count)))
            let target = db.isFinite ? min(1, max(0, (db + 68) / 55)) : 0
            smooth[band] += (target - smooth[band]) * (target > smooth[band] ? attack : release)
            packed |= UInt64(smooth[band] * 255) << (8 * band)
        }
        output.value.store(packed, ordering: .relaxed)
    }
}

final class SpectrumOutput: Sendable {
    let value = Atomic<UInt64>(0)
}

/// All Core Audio setup and teardown runs serially, never on the UI or I/O thread.
final class SpectrumTap: @unchecked Sendable {
    private let queue = DispatchQueue(label: "dev.notch.spectrum")
    private let system = AudioHardwareSystem.shared
    private var tap: AudioHardwareTap?
    private var device: AudioHardwareAggregateDevice?
    private var proc: AudioDeviceIOProcID?
    private var selected: String?
    let output = SpectrumOutput()

    static func matches(_ candidate: String, player: String) -> Bool {
        guard !player.isEmpty else { return false }
        let helper = player + ".helper"
        return candidate == player || candidate == helper || candidate.hasPrefix(helper + ".")
            || candidate == player + ".Helper" || candidate.hasPrefix(player + ".Helper.")
    }

    func select(_ player: String?) {
        queue.async { [self] in
            guard selected != player else { return }
            close()
            selected = player
            if let player { open(player, retry: true) }
        }
    }

    func shutdown() {
        queue.sync { selected = nil; close() }
    }

    private func open(_ player: String, retry: Bool) {
        do {
            let ids = try system.processes.compactMap { process -> AudioObjectID? in
                guard let id = try? process.bundleID, Self.matches(id, player: player) else { return nil }
                return process.id
            }
            guard !ids.isEmpty else {
                if retry {
                    queue.asyncAfter(deadline: .now() + 1) { [weak self] in
                        guard let self, self.selected == player, self.tap == nil else { return }
                        self.open(player, retry: false)
                    }
                }
                return
            }
            try startTap(including: ids)
        } catch { close() }
    }

    private func startTap(including ids: [AudioObjectID]) throws {
        let description = CATapDescription(monoMixdownOfProcesses: ids)
        description.name = "Native Notch Live Spectrum"
        description.isPrivate = true
        description.isProcessRestoreEnabled = true
        description.muteBehavior = .unmuted
        guard !description.isExclusive,
              let tap = try system.makeProcessTap(description: description) else { return }
        self.tap = tap
        let format = try tap.format
        guard format.mFormatID == kAudioFormatLinearPCM,
              format.mFormatFlags & kAudioFormatFlagIsFloat != 0,
              format.mBitsPerChannel == 32, format.mChannelsPerFrame == 1,
              let analyzer = SpectrumAnalyzer(rate: format.mSampleRate, output: output),
              let device = try system.makeAggregateDevice(description: [
                kAudioAggregateDeviceNameKey: description.name,
                kAudioAggregateDeviceUIDKey: UUID().uuidString,
                kAudioAggregateDeviceIsPrivateKey: true,
                kAudioAggregateDeviceTapAutoStartKey: true,
                kAudioAggregateDeviceTapListKey: [[kAudioSubTapUIDKey: description.uuid.uuidString]]
              ]) else { close(); return }
        self.device = device
        let result = AudioDeviceCreateIOProcIDWithBlock(&proc, device.id, nil) { _, input, _, _, _ in
            guard input.pointee.mNumberBuffers == 1 else { return }
            let buffer = input.pointee.mBuffers
            guard buffer.mNumberChannels == 1, let data = buffer.mData else { return }
            analyzer.ingest(data.assumingMemoryBound(to: Float.self),
                            count: Int(buffer.mDataByteSize) / MemoryLayout<Float>.stride)
        }
        guard result == noErr, let proc else { close(); return }
        try device.start(IOProcID: proc)
    }

    private func close() {
        if let device {
            if let proc {
                try? device.stop(IOProcID: proc)
                AudioDeviceDestroyIOProcID(device.id, proc)
            }
            try? system.destroyAggregateDevice(device)
        }
        if let tap { try? system.destroyProcessTap(tap) }
        proc = nil
        device = nil
        tap = nil
        output.value.store(0, ordering: .relaxed)
    }
}
