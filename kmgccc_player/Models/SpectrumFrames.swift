//
//  SpectrumFrames.swift
//  myPlayer2
//
//  Lazy binary loader for pre-recorded external-playback spectrum frames.
//  Binary payload lives in `Resources/Audio/SpectrumFrames.bin` (MSF1 format).
//

import Foundation

nonisolated struct SpectrumFrameData {
    static let fps: Double = 30.0
    static let frameCount: Int = 600
    static let waveBandCount: Int = 9
    static let audioBandCount: Int = 8
    static let waveformLength: Int = 64
    static let ledCount: Int = 11

    static let binaryMagic: UInt32 = 0x4D53_4631 // "MSF1"
    static let binaryVersion: UInt32 = 1
    static let headerByteCount: Int = 32

    nonisolated struct Storage: Sendable {
        let waveFrames: [Float]
        let ledLevels: [Float]
        let ledLeds: [Float]
        let audioRMS: [Float]
        let audioPeak: [Float]
        let audioDb: [Float]
        let audioSmoothedLevel: [Float]
        let audioBassEnergy: [Float]
        let audioTransientLevel: [Float]
        let audioMidEnergy: [Float]
        let audioLowBandDb: [Float]
        let audioLowBandLoudness: [Float]
        let audioKickPulse: [Float]
        let audioBands: [Float]
        let audioSmoothedBands: [Float]
        let audioWaveform: [Float]
    }

    private static let storage: Storage = loadFromBundle()

    static var waveFrames: [Float] { storage.waveFrames }
    static var ledLevels: [Float] { storage.ledLevels }
    static var ledLeds: [Float] { storage.ledLeds }
    static var audioRMS: [Float] { storage.audioRMS }
    static var audioPeak: [Float] { storage.audioPeak }
    static var audioDb: [Float] { storage.audioDb }
    static var audioSmoothedLevel: [Float] { storage.audioSmoothedLevel }
    static var audioBassEnergy: [Float] { storage.audioBassEnergy }
    static var audioTransientLevel: [Float] { storage.audioTransientLevel }
    static var audioMidEnergy: [Float] { storage.audioMidEnergy }
    static var audioLowBandDb: [Float] { storage.audioLowBandDb }
    static var audioLowBandLoudness: [Float] { storage.audioLowBandLoudness }
    static var audioKickPulse: [Float] { storage.audioKickPulse }
    static var audioBands: [Float] { storage.audioBands }
    static var audioSmoothedBands: [Float] { storage.audioSmoothedBands }
    static var audioWaveform: [Float] { storage.audioWaveform }

    static func resourceURL(in bundle: Bundle = .main) -> URL? {
        bundle.url(forResource: "SpectrumFrames", withExtension: "bin")
            ?? bundle.url(forResource: "SpectrumFrames", withExtension: "bin", subdirectory: "Audio")
    }

    static func loadFromBundle(_ bundle: Bundle = .main) -> Storage {
        guard let url = resourceURL(in: bundle),
              let data = try? Data(contentsOf: url, options: .mappedIfSafe),
              let decoded = decode(data)
        else {
            return zeroFallback()
        }
        return decoded
    }

    static func decode(_ data: Data) -> Storage? {
        let waveCount = frameCount * waveBandCount
        let ledCountTotal = frameCount * ledCount
        let bandsCount = frameCount * audioBandCount
        let waveformCount = frameCount * waveformLength
        let totalFloats = waveCount
            + frameCount
            + ledCountTotal
            + frameCount * 10
            + bandsCount * 2
            + waveformCount
        let expectedByteCount = headerByteCount + totalFloats * MemoryLayout<UInt32>.size
        guard data.count == expectedByteCount else { return nil }

        return data.withUnsafeBytes { rawBuffer -> Storage? in
            guard let base = rawBuffer.baseAddress else { return nil }
            func readUInt32(atByteOffset offset: Int) -> UInt32 {
                var value: UInt32 = 0
                withUnsafeMutableBytes(of: &value) { dst in
                    dst.copyMemory(from: UnsafeRawBufferPointer(start: base.advanced(by: offset), count: 4))
                }
                return UInt32(littleEndian: value)
            }

            guard readUInt32(atByteOffset: 0) == binaryMagic,
                  readUInt32(atByteOffset: 4) == binaryVersion,
                  readUInt32(atByteOffset: 8) == Float32(fps).bitPattern,
                  readUInt32(atByteOffset: 12) == UInt32(frameCount),
                  readUInt32(atByteOffset: 16) == UInt32(waveBandCount),
                  readUInt32(atByteOffset: 20) == UInt32(audioBandCount),
                  readUInt32(atByteOffset: 24) == UInt32(waveformLength),
                  readUInt32(atByteOffset: 28) == UInt32(ledCount)
            else { return nil }

            var cursor = headerByteCount
            func readFloats(count: Int) -> [Float] {
                var result = [Float](repeating: 0, count: count)
                for i in 0..<count {
                    result[i] = Float(bitPattern: readUInt32(atByteOffset: cursor))
                    cursor += 4
                }
                return result
            }

            return Storage(
                waveFrames: readFloats(count: waveCount),
                ledLevels: readFloats(count: frameCount),
                ledLeds: readFloats(count: ledCountTotal),
                audioRMS: readFloats(count: frameCount),
                audioPeak: readFloats(count: frameCount),
                audioDb: readFloats(count: frameCount),
                audioSmoothedLevel: readFloats(count: frameCount),
                audioBassEnergy: readFloats(count: frameCount),
                audioTransientLevel: readFloats(count: frameCount),
                audioMidEnergy: readFloats(count: frameCount),
                audioLowBandDb: readFloats(count: frameCount),
                audioLowBandLoudness: readFloats(count: frameCount),
                audioKickPulse: readFloats(count: frameCount),
                audioBands: readFloats(count: bandsCount),
                audioSmoothedBands: readFloats(count: bandsCount),
                audioWaveform: readFloats(count: waveformCount)
            )
        }
    }

    static func zeroFallback() -> Storage {
        Storage(
            waveFrames: [Float](repeating: 0, count: frameCount * waveBandCount),
            ledLevels: [Float](repeating: 0, count: frameCount),
            ledLeds: [Float](repeating: 0, count: frameCount * ledCount),
            audioRMS: [Float](repeating: 0, count: frameCount),
            audioPeak: [Float](repeating: 0, count: frameCount),
            audioDb: [Float](repeating: -120, count: frameCount),
            audioSmoothedLevel: [Float](repeating: 0, count: frameCount),
            audioBassEnergy: [Float](repeating: 0, count: frameCount),
            audioTransientLevel: [Float](repeating: 0, count: frameCount),
            audioMidEnergy: [Float](repeating: 0, count: frameCount),
            audioLowBandDb: [Float](repeating: -120, count: frameCount),
            audioLowBandLoudness: [Float](repeating: 0, count: frameCount),
            audioKickPulse: [Float](repeating: 0, count: frameCount),
            audioBands: [Float](repeating: 0, count: frameCount * audioBandCount),
            audioSmoothedBands: [Float](repeating: 0, count: frameCount * audioBandCount),
            audioWaveform: [Float](repeating: 0, count: frameCount * waveformLength)
        )
    }
}
