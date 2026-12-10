import Foundation
import Testing

@testable import VoiceKit

/// `VOICEKIT_KOKORO_MODELS`: an installed Kokoro-82M folder (only read).
private let kokoroModels = environmentDirectory("VOICEKIT_KOKORO_MODELS")
/// `VOICEKIT_KOKORO_RENDER`: a plan file, one render per line: `output path<TAB>voice<TAB>speed<TAB>text`.
private let renderPlan = ProcessInfo.processInfo.environment["VOICEKIT_KOKORO_RENDER"]

/// Renders speech with the real Kokoro engine into 24 kHz WAV files, as training and evaluation
/// material for a wake phrase. An instrument, not a check: it runs only with both variables set,
/// skips outputs that already exist, and plays nothing.
///
///     VOICEKIT_KOKORO_MODELS=<Kokoro-82M folder> VOICEKIT_KOKORO_RENDER=<plan.tsv> \
///         swift test --filter KokoroRenderTests
///
/// Under `swift test` MLX finds its Metal library only beside the test binary; without it the
/// first synthesis stops the process ("Failed to load the default metallib"). After a build:
///
///     cd .build/out/Products/Debug/VoiceKitTests.xctest/Contents && \
///         cp Resources/mlx-swift_Cmlx.bundle/Contents/Resources/default.metallib MacOS/mlx.metallib
struct KokoroRenderTests {
    @Test(.enabled(if: kokoroModels != nil && renderPlan != nil,
                   "set VOICEKIT_KOKORO_MODELS and VOICEKIT_KOKORO_RENDER"))
    func rendersThePlan() async throws {
        let models = try #require(kokoroModels)
        let plan = try String(contentsOfFile: try #require(renderPlan), encoding: .utf8)
        let engine = KokoroEngine(modelDirectory: models)
        var rendered = 0, skipped = 0, failed = 0
        let started = Date()
        var audioSeconds = 0.0
        for line in plan.split(separator: "\n") {
            let fields = line.split(separator: "\t", maxSplits: 3).map(String.init)
            guard fields.count == 4, let speed = Float(fields[2]) else { continue }
            let output = URL(fileURLWithPath: fields[0])
            if FileManager.default.fileExists(atPath: output.path) {
                skipped += 1
                continue
            }
            do {
                let samples = try await engine.synthesize(text: fields[3], voice: fields[1], speed: speed)
                try FileManager.default.createDirectory(
                    at: output.deletingLastPathComponent(), withIntermediateDirectories: true)
                try KokoroVoice.wave(samples).write(to: output, options: .atomic)
                audioSeconds += Double(samples.count) / Double(KokoroEngine.sampleRate)
                rendered += 1
            } catch {
                failed += 1
                print("failed: \(output.lastPathComponent): \(error)")
            }
        }
        let seconds = Date().timeIntervalSince(started)
        print("Kokoro render: \(rendered) rendered, \(skipped) already there, \(failed) failed; "
            + String(format: "%.0f s of audio in %.0f s", audioSeconds, seconds))
    }
}
