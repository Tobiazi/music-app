import AVFoundation
import XCTest
@testable import Musa

/// The second player of a crossfade must play the same moment of the track
/// as the queue player before the sound moves over to it.
@MainActor
final class CrossfadeTests: XCTestCase {
    private var file: URL!

    override func setUpWithError() throws {
        file = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).wav")
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1))
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 44_100 * 40))
        buffer.frameLength = buffer.frameCapacity
        try AVAudioFile(forWriting: file, settings: format.settings).write(from: buffer)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: file)
    }


    func testTheTailGetsInStepAndStaysMuted() async throws {
        let item = AVPlayerItem(url: file)
        let main = AVPlayer(playerItem: item)
        main.volume = 0
        main.play()
        for _ in 0..<100 where main.timeControlStatus != .playing { try await Task.sleep(for: .milliseconds(100)) }
        try XCTSkipUnless(main.timeControlStatus == .playing, "this Mac plays no sound")

        let tail = CrossfadeTail(url: file, following: item)
        defer {
            tail.stop()
            main.pause()
        }
        var offsets: [String] = []
        for _ in 0..<150 where !tail.isInStep {
            try await Task.sleep(for: .milliseconds(100))
            offsets.append(tail.isPlaying ? String(format: "%.3f", tail.offset) : "off")
        }
        print("Tail offsets: \(offsets.joined(separator: " "))")
        XCTAssertTrue(tail.isInStep, offsets.joined(separator: " "))
        XCTAssertTrue(tail.isPlaying)
        XCTAssertEqual(tail.offset, 0, accuracy: 0.05)
        XCTAssertEqual(tail.player.volume, 0)

        tail.letGo()
        XCTAssertEqual(tail.player.rate, 1)
        tail.stop()
        XCTAssertNil(tail.player.currentItem)
    }
}
