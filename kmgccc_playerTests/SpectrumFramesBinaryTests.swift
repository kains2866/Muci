import CryptoKit
import Foundation
import XCTest
@testable import kmgccc_player

final class SpectrumFramesBinaryTests: XCTestCase {
    func testBundledBinaryMatchesOriginalPayloadBitForBit() throws {
        let url = try XCTUnwrap(SpectrumFrameData.resourceURL(in: .main), "Missing bundled SpectrumFrames.bin")
        let rawData = try Data(contentsOf: url)
        XCTAssertEqual(rawData.count, 266_432)

        let blobDigest = SHA256.hash(data: rawData).map { String(format: "%02x", $0) }.joined()
        XCTAssertEqual(blobDigest, "bb2b7b24eeb9bcd39ade259e233b4caa54f483774e57029126c28d2a706d74c4")

        // Verify public accessors match exact counts and spot-checked IEEE-754 bit patterns.
        XCTAssertEqual(SpectrumFrameData.waveFrames.count, 600 * 9)
        XCTAssertEqual(SpectrumFrameData.ledLevels.count, 600)
        XCTAssertEqual(SpectrumFrameData.ledLeds.count, 600 * 11)
        XCTAssertEqual(SpectrumFrameData.audioRMS.count, 600)
        XCTAssertEqual(SpectrumFrameData.audioPeak.count, 600)
        XCTAssertEqual(SpectrumFrameData.audioDb.count, 600)
        XCTAssertEqual(SpectrumFrameData.audioSmoothedLevel.count, 600)
        XCTAssertEqual(SpectrumFrameData.audioBassEnergy.count, 600)
        XCTAssertEqual(SpectrumFrameData.audioTransientLevel.count, 600)
        XCTAssertEqual(SpectrumFrameData.audioMidEnergy.count, 600)
        XCTAssertEqual(SpectrumFrameData.audioLowBandDb.count, 600)
        XCTAssertEqual(SpectrumFrameData.audioLowBandLoudness.count, 600)
        XCTAssertEqual(SpectrumFrameData.audioKickPulse.count, 600)
        XCTAssertEqual(SpectrumFrameData.audioBands.count, 600 * 8)
        XCTAssertEqual(SpectrumFrameData.audioSmoothedBands.count, 600 * 8)
        XCTAssertEqual(SpectrumFrameData.audioWaveform.count, 600 * 64)

        XCTAssertEqual(SpectrumFrameData.waveFrames[45].bitPattern, 0x3e32_c40d)
        XCTAssertEqual(SpectrumFrameData.waveFrames[2700].bitPattern, 0x3eb5_9ad8)
        XCTAssertEqual(SpectrumFrameData.ledLevels[5].bitPattern, 0x3f4f_a5d3)
        XCTAssertEqual(SpectrumFrameData.ledLevels[599].bitPattern, 0x3f0a_5109)
        XCTAssertEqual(SpectrumFrameData.audioRMS[5].bitPattern, 0x3ed5_0636)
        XCTAssertEqual(SpectrumFrameData.audioDb[0].bitPattern, 0xc2f0_0000)
        XCTAssertEqual(SpectrumFrameData.audioDb[5].bitPattern, 0xc0f3_bcea)
        XCTAssertEqual(SpectrumFrameData.audioDb[599].bitPattern, 0xc1fa_139c)

        // Re-encode all 16 decoded arrays and verify payload SHA-256 matches bit-for-bit.
        var hasher = SHA256()
        let allArrays: [[Float]] = [
            SpectrumFrameData.waveFrames,
            SpectrumFrameData.ledLevels,
            SpectrumFrameData.ledLeds,
            SpectrumFrameData.audioRMS,
            SpectrumFrameData.audioPeak,
            SpectrumFrameData.audioDb,
            SpectrumFrameData.audioSmoothedLevel,
            SpectrumFrameData.audioBassEnergy,
            SpectrumFrameData.audioTransientLevel,
            SpectrumFrameData.audioMidEnergy,
            SpectrumFrameData.audioLowBandDb,
            SpectrumFrameData.audioLowBandLoudness,
            SpectrumFrameData.audioKickPulse,
            SpectrumFrameData.audioBands,
            SpectrumFrameData.audioSmoothedBands,
            SpectrumFrameData.audioWaveform,
        ]
        for array in allArrays {
            var buffer = Data(capacity: array.count * 4)
            for value in array {
                var bits = value.bitPattern.littleEndian
                withUnsafeBytes(of: &bits) { buffer.append(contentsOf: $0) }
            }
            hasher.update(data: buffer)
        }
        let payloadDigest = hasher.finalize().map { String(format: "%02x", $0) }.joined()
        XCTAssertEqual(payloadDigest, "c8f4bda315a338076e2feda31c855be8ac70d48c9801740af3c18f6954c537ce")
    }

    func testDecodeRejectsCorruptAndTruncatedPayloadsAndFallbackHasValidLengths() {
        XCTAssertNil(SpectrumFrameData.decode(Data()))
        XCTAssertNil(SpectrumFrameData.decode(Data(repeating: 0, count: 64)))
        XCTAssertNil(SpectrumFrameData.decode(Data(repeating: 0xFF, count: 266_432)))

        let fallback = SpectrumFrameData.zeroFallback()
        XCTAssertEqual(fallback.waveFrames.count, 600 * 9)
        XCTAssertEqual(fallback.ledLeds.count, 600 * 11)
        XCTAssertEqual(fallback.audioBands.count, 600 * 8)
        XCTAssertEqual(fallback.audioWaveform.count, 600 * 64)
        XCTAssertEqual(fallback.audioDb.first, -120)
    }
}
