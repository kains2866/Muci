import AVFoundation
import Foundation
import XCTest
@testable import kmgccc_player

final class RendererDSPLookaheadTests: XCTestCase {
    private let mono = DSPAudioFormat(sampleRate: 48_000, channelCount: 1,
        rawLayoutData: nil, channelLabels: [UInt32(kAudioChannelLabel_Mono)], layoutIsKnown: true)

    func testContinuousSegmentsKeepTheirFixedGainAndDecodeCursor() throws {
        let first = LookaheadPCMProvider(samples: [1, 2, 3, 4, 5])
        let second = LookaheadPCMProvider(samples: [6, 7, 8])
        try first.seek(to: 4)
        let ranges = [
            RendererDSPSourceRange(source: first, format: mono, presentationStartSeconds: 0,
                normalizationGain: 0.5, decodePosition: 4),
            RendererDSPSourceRange(source: second, format: mono, presentationStartSeconds: 5 / 48_000.0,
                normalizationGain: 2, decodePosition: 0)
        ]
        let future = try XCTUnwrap(RendererDSPLookahead.read(frameCount: 4, format: mono,
            segmentIndex: 0, sourceFrame: 3, segmentCount: ranges.count, segmentAt: { ranges[$0] }))
        XCTAssertEqual(future.data, [2, 2.5, 12, 14])
        XCTAssertEqual(first.position, 4)
        XCTAssertEqual(second.position, 0)
    }

    func testEOFAndFormatBoundaryDrainWithoutAddingSourceFrames() throws {
        let first = LookaheadPCMProvider(samples: [1, 2])
        let otherFormat = DSPAudioFormat(sampleRate: 96_000, channelCount: 1,
            rawLayoutData: nil, channelLabels: [UInt32(kAudioChannelLabel_Mono)], layoutIsKnown: true)
        let ranges = [
            RendererDSPSourceRange(source: first, format: mono, presentationStartSeconds: 0,
                normalizationGain: 1, decodePosition: 0),
            RendererDSPSourceRange(source: LookaheadPCMProvider(samples: [8]), format: otherFormat,
                presentationStartSeconds: 2 / 48_000.0, normalizationGain: 1, decodePosition: 0)
        ]
        let future = try XCTUnwrap(RendererDSPLookahead.read(frameCount: 4, format: mono,
            segmentIndex: 0, sourceFrame: 1, segmentCount: ranges.count, segmentAt: { ranges[$0] }))
        // The window ends at the boundary; the processor drains the rest.
        XCTAssertEqual(future.frames, 1)
        XCTAssertEqual(future.data, [2])
        XCTAssertEqual(first.totalFrames, 2)
        XCTAssertEqual(first.position, 0)
    }

    func testTimeGapDoesNotPretendToBeGapless() throws {
        let ranges = [
            RendererDSPSourceRange(source: LookaheadPCMProvider(samples: [1]), format: mono,
                presentationStartSeconds: 0, normalizationGain: 1, decodePosition: 0),
            RendererDSPSourceRange(source: LookaheadPCMProvider(samples: [8]), format: mono,
                presentationStartSeconds: 1, normalizationGain: 1, decodePosition: 0)
        ]
        let future = try RendererDSPLookahead.read(frameCount: 2, format: mono,
            segmentIndex: 0, sourceFrame: 1, segmentCount: ranges.count, segmentAt: { ranges[$0] })
        XCTAssertNil(future)
    }

    func testLookaheadBudgetIsTimeBasedWithAFrameFloor() {
        XCTAssertEqual(RendererDSPLookahead.maximumFrames(sampleRate: 192_000), 57_600)
        XCTAssertEqual(RendererDSPLookahead.maximumFrames(sampleRate: 8_000),
                       RendererDSPLookahead.minimumFrameBudget)
        XCTAssertGreaterThanOrEqual(RendererDSPLookahead.maximumFrames,
                                    RendererDSPLookahead.maximumFrames(sampleRate: 384_000))
    }

    func testDecoderFailureIsNotReplacedBySilence() {
        let source = LookaheadPCMProvider(samples: [1], declaredFrames: 4)
        let range = RendererDSPSourceRange(source: source, format: mono,
            presentationStartSeconds: 0, normalizationGain: 1, decodePosition: 0)
        XCTAssertThrowsError(try RendererDSPLookahead.read(frameCount: 2, format: mono,
            segmentIndex: 0, sourceFrame: 1, segmentCount: 1, segmentAt: { _ in range }))
        XCTAssertEqual(source.position, 0)
    }

    func testMP3OnePacketEarlyEOFPreservesAudioAndFillsDeclaredTail() throws {
        let normal = try mp3Source(extraPackets: 0)
        let source = try mp3Source(extraPackets: 1)
        let decoded = try XCTUnwrap(normal.nextChunk(maxFrames: 8192))
        let prefix = try XCTUnwrap(source.nextChunk(maxFrames: 8192))
        XCTAssertTrue(decoded.data.contains { $0 != 0 })
        XCTAssertEqual(prefix.data, decoded.data)
        XCTAssertNil(try normal.nextChunk(maxFrames: 8192))

        let tailStart = normal.totalFrames
        let missingFrames = 1152
        let silence = [Float](repeating: 0, count: missingFrames)
        XCTAssertEqual(source.totalFrames - tailStart, Int64(missingFrames))
        let range = RendererDSPSourceRange(source: source, format: source.sourceDSPFormat,
            presentationStartSeconds: 0, normalizationGain: 1, decodePosition: tailStart)
        let lookahead = try RendererDSPLookahead.read(frameCount: 128, format: source.sourceDSPFormat,
            segmentIndex: 0, sourceFrame: tailStart, segmentCount: 1, segmentAt: { _ in range })
        XCTAssertEqual(lookahead?.data, Array(silence.prefix(128)))
        XCTAssertEqual(try source.nextChunk(maxFrames: 8192)?.data, silence)
        XCTAssertNil(try source.nextChunk(maxFrames: 8192))

        try source.seek(to: tailStart + 128)
        XCTAssertEqual(try source.nextChunk(maxFrames: 8192)?.data, Array(silence.dropFirst(128)))
        XCTAssertNil(try source.nextChunk(maxFrames: 8192))
        try source.seek(to: 0)
        XCTAssertEqual(try source.nextChunk(maxFrames: 8192)?.data, decoded.data)
    }

    func testMP3TwoPacketEarlyEOFStillThrows() throws {
        let source = try mp3Source(extraPackets: 2)
        let prefix = try XCTUnwrap(source.nextChunk(maxFrames: 8192))
        XCTAssertEqual(source.totalFrames - Int64(prefix.frames), 2304)
        XCTAssertThrowsError(try source.nextChunk(maxFrames: 8192)) { error in
            XCTAssertEqual((error as NSError).domain, NSOSStatusErrorDomain)
            XCTAssertEqual((error as NSError).code, Int(kAudioFileEndOfFileError))
        }
    }

    func testMP3TailStillThrowsWhenPlaybackRecoveryIsDisabled() throws {
        let source = try mp3Source(extraPackets: 1, recoverMP3TailEOF: false)
        _ = try XCTUnwrap(source.nextChunk(maxFrames: 8192))
        XCTAssertThrowsError(try source.nextChunk(maxFrames: 8192))
    }

    private func mp3Source(extraPackets: UInt8, recoverMP3TailEOF: Bool = true) throws -> AVFilePCMProvider {
        // Core Audio documents the past-EOF read error this fixture relies on in macOS 27.
        if #unavailable(macOS 27) { throw XCTSkip("The MP3 EOF fixture requires macOS 27 or later.") }
        // A generated 100 ms, 440 Hz mono tone (44.1 kHz, 32 kbit/s).
        // The Info header starts at byte 21; byte 32 holds the packet count (5).
        var data = try XCTUnwrap(Data(base64Encoded: """
        //tAwAAAAAAAAAAAAAAAAAAAAAAASW5mbwAAAA8AAAAFAAACwABoaGhoaGhoaGhoaGhoaGhoaGhojo6Ojo6Ojo6Ojo6Ojo6O
        jo6Ojo60tLS0tLS0tLS0tLS0tLS0tLS0tNra2tra2tra2tra2tra2tra2tra//////////////////////////8AAAAATGF2
        YzYyLjI4AAAAAAAAAAAAAAAAJAMGAAAAAAAAAsBGZU2yAAAAAAD/+xDEAAAEdBNVVJCAMKYJrzcaIAIAAa05QAABWTo9UFAI
        BgkB8HwfB8oCAIBhEHwf1Ag7E4f4g3AEk/bAYDgcDgAAAAAAKIkqmRRkCOkCSBaj94UB8BMb8CKUL6gaEvwkDSoAAADgCf/7
        EsQCgoUcHS+90AAgm4OldY7gTIAAAOC4IEAFJQRgMbD4SaWFOYlBOYKASCQCLJAoAmvd3f+v1AASwAU7WEJZkYYYjCbpcmbj
        jCYZAgaRl30JAVOxOwf/v////03fpjDQ4w4dMdODPv/7EMQEggUEHxgN+yJAsoOkaZ9kTIMwrxvjUM4cNOsbQwngbTXMAgZu
        qHV+awbJpaHP1/QAVFAYAD+JFmIIb85g0BWGZyu4ZkgVxg1gXnEsYxRhjmE8g5LwT/sz/7f//6oAAADAAWAA//sSxAODxVgf
        J6z7giCtBCRCvAAEAKAoJgYOY8hgYBTmPGt6fUUZisOJEs6QAmAQMpdO91f/8h+qGRGACYC4CJgIAmGCkF4aByqZnDjXmG6E
        mYNIEpgHgbmBeBOYFYE5deL28I0BIgEC//sQxAKABPw7SBmjgACQhaDDnmAAGC8LCjIInhXB8mWsMWMlNv3IilnHB2N5vJkA
        REWZhUFfljwswAOAFQxjtE1PET4BaLyT4TYyn6dQ1W6kiAQkJA1Bo99Z3iJMQU1FMy4xMDCqqqo=
        """, options: .ignoreUnknownCharacters))
        XCTAssertEqual(data[32], 5)
        data[32] += extraPackets
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).mp3")
        try data.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        return try AVFilePCMProvider(file: AVAudioFile(forReading: url), recoverMP3TailEOF: recoverMP3TailEOF)
    }

    func testAVFilePeekReusesPrefixAndRestoresRandomReplay() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("frames.wav")
        let format = try XCTUnwrap(AVAudioFormat(commonFormat: .pcmFormatFloat32,
            sampleRate: 48_000, channels: 1, interleaved: false))
        let samples = (0..<512).map { Float($0) / 1024 }
        do {
            let output = try AVAudioFile(forWriting: url, settings: format.settings,
                                        commonFormat: .pcmFormatFloat32, interleaved: false)
            let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 512))
            buffer.frameLength = 512
            let channel = try XCTUnwrap(buffer.floatChannelData)[0]
            for index in samples.indices { channel[index] = samples[index] }
            try output.write(from: buffer)
        }
        let file = try AVAudioFile(forReading: url, commonFormat: .pcmFormatFloat32, interleaved: false)
        let source = AVFilePCMProvider(file: file)
        try source.seek(to: 0)
        source.setDSPReadAheadEnabled(true)
        XCTAssertEqual(try source.nextChunk(maxFrames: 128)?.data, Array(samples[0..<128]))
        let physicalCursor = file.framePosition
        XCTAssertEqual(try source.peekChunk(at: 64, maxFrames: 32, restoringTo: 128)?.data, Array(samples[64..<96]))
        XCTAssertEqual(file.framePosition, physicalCursor)
        XCTAssertEqual(try source.peekChunk(at: 128, maxFrames: 64, restoringTo: 128)?.data, Array(samples[128..<192]))
        XCTAssertEqual(try source.nextChunk(maxFrames: 128)?.data, Array(samples[128..<256]))
        let replayCursor = file.framePosition
        XCTAssertEqual(try source.peekChunk(at: 10, maxFrames: 16, restoringTo: 256)?.data, Array(samples[10..<26]))
        XCTAssertEqual(file.framePosition, replayCursor)
        XCTAssertEqual(try source.nextChunk(maxFrames: 64)?.data, Array(samples[256..<320]))
        try source.seek(to: 44)
        XCTAssertEqual(try source.nextChunk(maxFrames: 8)?.data, Array(samples[44..<52]))
    }
}

private nonisolated final class LookaheadPCMProvider: RendererPCMProvider, @unchecked Sendable {
    let samples: [Float]
    let totalFrames: AVAudioFramePosition
    private(set) var position: AVAudioFramePosition = 0
    var sourceChannelCount: Int { 1 }
    var sourceSampleRate: Double { 48_000 }

    init(samples: [Float], declaredFrames: Int? = nil) {
        self.samples = samples
        totalFrames = AVAudioFramePosition(declaredFrames ?? samples.count)
    }

    func nextChunk(maxFrames: AVAudioFrameCount) throws -> CanonicalPCM? {
        let offset = Int(position)
        guard offset < samples.count else { return nil }
        let count = min(Int(maxFrames), samples.count - offset)
        position += AVAudioFramePosition(count)
        return CanonicalPCM(frames: count, channelCount: 1, sampleRate: 48_000,
                            data: Array(samples[offset..<(offset + count)]))
    }

    func seek(to position: AVAudioFramePosition) throws { self.position = max(0, min(position, totalFrames)) }
}
