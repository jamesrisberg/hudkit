import Accelerate
import Foundation
import Misaki
import MLX
import MLXNN
import MLXOptimizers
import MLXRandom

/// Progress update emitted by `CustomWakeTrainer` during on-Mac training.
public struct CustomWakeTrainingProgress: Codable, Equatable, Sendable {
    public enum Phase: String, Codable, Equatable, Sendable {
        case preparing
        case synthesizingPositives
        case synthesizingHardNegatives
        case buildingSharedNegatives
        case extractingFeatures
        case trainingModel
        case saving
    }

    public let phase: Phase
    /// Overall progress in `0...1`.
    public let progress: Double
    public let message: String

    public init(phase: Phase, progress: Double, message: String) {
        self.phase = phase
        self.progress = min(max(progress, 0), 1)
        self.message = message
    }
}

/// Synthesis seam so `CustomWakeTrainer` uses live `KokoroEngine` in production and a fast
/// deterministic fake in unit tests.
public protocol WakeSpeechSynthesizing: Sendable {
    /// Synthesizes `text` using `voice` at `speed` and returns 16 kHz mono Float32 samples.
    func synthesize16k(text: String, voice: String, speed: Float) async throws -> [Float]
}

/// Feature extraction seam so `CustomWakeTrainer` uses live `WakeFeaturePipeline` in production
/// and a fast deterministic fake in unit tests.
public protocol WakeEmbeddingExtracting: Sendable {
    var inputDim: Int { get }
    func extractWindows(from samples16k: [Float]) async throws -> [[Float]]
}

/// Live `KokoroEngine` synthesizer adapter (resamples 24 kHz → 16 kHz mono).
public struct KokoroWakeSynthesizer: WakeSpeechSynthesizing {
    private let engine: KokoroEngine

    public init(modelDirectory: URL) {
        self.engine = KokoroEngine(modelDirectory: modelDirectory)
    }

    public func synthesize16k(text: String, voice: String, speed: Float) async throws -> [Float] {
        let samples24k = try await engine.synthesize(text: text, voice: voice, speed: speed)
        return try CustomWakeStore.resampleTo16k(samples24k, from: Double(KokoroEngine.sampleRate))
    }
}

/// Live `WakeFeaturePipeline` extractor adapter (isolated in an actor so ONNX calls stay serial).
public actor OpenWakeWordFeatureExtractor: WakeEmbeddingExtracting {
    public nonisolated let inputDim: Int
    private let pipeline: WakeFeaturePipeline

    public init(featuresDirectory: URL, featureFrames: Int = WakeFeaturePipeline.defaultFeatureFrames) throws {
        self.pipeline = try WakeFeaturePipeline(directory: featuresDirectory, featureFrames: featureFrames)
        self.inputDim = featureFrames * WakeFeaturePipeline.embeddingSize
    }

    public func extractWindows(from samples16k: [Float]) async throws -> [[Float]] {
        try pipeline.extractWindows(from: samples16k)
    }
}

/// Head optimization seam: defaults to `MLXWakeHeadTrainer` (Apple Silicon MLX 2-pass AdamW
/// with hard-negative mining). Unit tests under `swift test` (where `mlx.metallib` is absent)
/// can inject a lightweight fake while exercising the rest of `CustomWakeTrainer`.
public protocol WakeHeadTraining: Sendable {
    func train(
        phrase: String,
        inputDim: Int,
        posWindows: [[Float]],
        genNegWindows: [[Float]],
        hardNegWindows: [[Float]],
        earlyNegWindows: [[Float]],
        configuration: CustomWakeTrainer.Configuration,
        onProgress: @Sendable (CustomWakeTrainingProgress) -> Void
    ) throws -> WakeMLPWeights
}

/// Live `mlx-swift` 2-pass classifier trainer with hard-negative mining and label smoothing.
public struct MLXWakeHeadTrainer: WakeHeadTraining {
    public init() {}

    public func train(
        phrase: String,
        inputDim: Int,
        posWindows: [[Float]],
        genNegWindows: [[Float]],
        hardNegWindows: [[Float]],
        earlyNegWindows: [[Float]],
        configuration: CustomWakeTrainer.Configuration,
        onProgress: @Sendable (CustomWakeTrainingProgress) -> Void
    ) throws -> WakeMLPWeights {
        try CustomWakeTrainer.trainMLXHead(
            phrase: phrase, inputDim: inputDim,
            posWindows: posWindows, genNegWindows: genNegWindows,
            hardNegWindows: hardNegWindows, earlyNegWindows: earlyNegWindows,
            configuration: configuration, onProgress: onProgress)
    }
}

/// Pure-Swift on-Mac custom wake-word trainer using MLX (`MLXNN` + `MLXOptimizers`), Kokoro-82M
/// synthetic positives/negatives, automatic Misaki phonetic near-misses, pure-DSP augmentation
/// (reverb, colored/babble noise, matched zero/room-tone/speech contexts), and 2-pass hard
/// negative mining. Requires zero Python and zero 17.5 GB negative-bank download.
public struct CustomWakeTrainer: Sendable {
    public struct Configuration: Sendable {
        public var voices: [String]
        public var speeds: [Float]
        public var positiveAugmentations: Int
        public var enrollmentAugmentations: Int
        public var hardNegativeAugmentations: Int
        public var hiddenDim: Int
        public var pass1Epochs: Int
        public var pass2Epochs: Int
        public var batchSize: Int
        public var fpWeight: Float
        public var seed: UInt64
        /// Optional MLX device override (e.g. `.cpu` for headless unit tests without `mlx.metallib`).
        public var device: Device?

        public static let standard = Configuration(
            voices: CustomWakeTrainer.defaultTrainVoices,
            speeds: [0.80, 1.00, 1.25],
            positiveAugmentations: 6,
            enrollmentAugmentations: 12,
            hardNegativeAugmentations: 4,
            hiddenDim: 64,
            pass1Epochs: 18,
            pass2Epochs: 14,
            batchSize: 256,
            fpWeight: 4.0,
            seed: 42,
            device: nil)

        public init(
            voices: [String] = CustomWakeTrainer.defaultTrainVoices,
            speeds: [Float] = [0.80, 1.00, 1.25],
            positiveAugmentations: Int = 6,
            enrollmentAugmentations: Int = 12,
            hardNegativeAugmentations: Int = 4,
            hiddenDim: Int = 64,
            pass1Epochs: Int = 18,
            pass2Epochs: Int = 14,
            batchSize: Int = 256,
            fpWeight: Float = 4.0,
            seed: UInt64 = 42,
            device: Device? = nil
        ) {
            self.voices = voices
            self.speeds = speeds
            self.positiveAugmentations = positiveAugmentations
            self.enrollmentAugmentations = enrollmentAugmentations
            self.hardNegativeAugmentations = hardNegativeAugmentations
            self.hiddenDim = hiddenDim
            self.pass1Epochs = pass1Epochs
            self.pass2Epochs = pass2Epochs
            self.batchSize = batchSize
            self.fpWeight = fpWeight
            self.seed = seed
            self.device = device
        }
    }

    public enum Failure: LocalizedError {
        case invalidPhrase(String)
        case insufficientTrainingData
        public var errorDescription: String? {
            switch self {
            case .invalidPhrase(let reason): return reason
            case .insufficientTrainingData: return "Not enough audio examples were generated to train the wake model."
            }
        }
    }

    /// All 28 English Kokoro-82M voices (Apache-2.0 weights, none of the 5 CC-BY packs).
    public static let defaultTrainVoices: [String] = KokoroModels.voices.map(\.id)

    /// Diverse public conversational sentences + `"Hey ..."` greetings cached once on-Mac as
    /// shared general negative embeddings and reused for every subsequent custom phrase.
    public static let sharedNegativeSentences: [String] = [
        "The quick brown fox jumps over the lazy dog near the river bank.",
        "Can you send me the quarterly budget spreadsheet before noon today?",
        "I think the meeting got moved to Thursday afternoon in conference room B.",
        "We should probably grab some coffee before diving into the pull request.",
        "Let me check my calendar and get back to you in about ten minutes.",
        "The weather forecast says it might rain all weekend across the coast.",
        "Did you hear what happened during the game last night? It went to overtime.",
        "Please remember to lock the front door when you leave the office tonight.",
        "I left my charger on the kitchen counter right next to the toaster.",
        "That new restaurant downtown has incredible noodles and friendly service.",
        "Could you turn the music down just a little bit while I take this call?",
        "We need to order more paper towels, coffee beans, and sparkling water.",
        "The train was delayed by fifteen minutes because of a signal problem.",
        "She finished reading the entire trilogy over the holiday weekend.",
        "Let's review the deployment checklist one more time before tagging a release.",
        "Have you tried restarting the router or switching to the five gigahertz band?",
        "My dog always barks whenever the delivery truck pulls up to the driveway.",
        "The museum opens at ten in the morning and stays open until six.",
        "I accidentally muted myself during the presentation and talked for two minutes.",
        "Can someone share the link to the design mockups in the team channel?",
        "There are twenty seven open issues left in the milestone for next month.",
        "The sourdough bread came out crisp on the outside and soft in the middle.",
        "Remember to save your changes before switching branches in the terminal.",
        "He walked three miles along the beach watching the tide come in.",
        "The flight from Boston to Chicago departs from gate fourteen at eight thirty.",
        "Why does the printer always run out of ink right when you need a boarding pass?",
        "We planted tomatoes, basil, rosemary, and peppers in the backyard garden.",
        "Her presentation covered latency budgets, memory usage, and battery life.",
        "I'm going to take a quick walk around the block to clear my head.",
        "The documentary about deep sea exploration had stunning underwater footage.",
        "Check whether the backup script completed without errors overnight.",
        "You can park in the garage behind the library for two dollars an hour.",
        "The orchestra played Beethoven's seventh symphony to a packed concert hall.",
        "Let's grab lunch at the taco truck on Fifth Street around twelve thirty.",
        // Conversational "Hey ..." greetings so the head never triggers on "Hey" alone.
        "Hey there, how is your day going so far?",
        "Hey everyone, thanks for joining the call on short notice.",
        "Hey buddy, did you see the message I sent earlier?",
        "Hey wait a second, I think you dropped your keys.",
        "Hey listen, we really need to finish this report before five.",
        "Hey look at that sunset out the window right now.",
        "Hey guys, what do you want to order for dinner tonight?",
        "Hey friend, it has been way too long since we caught up.",
        "Hey excuse me, do you know where the nearest subway station is?",
        "Hey sorry to interrupt, do you have a quick minute?",
        "Hey morning, did you sleep well last night?",
        "Hey folks, let's get started with the weekly standup.",
        "Hey please don't forget to attach the slides to the email.",
        "Hey check this out, the build finally turned green.",
        "Hey can you hand me that notebook on the desk?",
        "Hey stop for a second and listen to that bird outside.",
        "Hey what time does the movie actually start tonight?",
        "Hey how did the interview go this afternoon?",
        "Hey where did you put the extra set of headphones?",
        "Hey thanks a ton for helping debug that race condition.",
        "Hey doctor, my knee has been aching after running.",
        "Hey partner, ready to review the contract terms?",
        "Hey captain, the wind is picking up from the northwest.",
        "Hey neighbor, I brought over some extra lemons from our tree.",
        "Hey teacher, could you explain that last equation again?",
        "Hey coach, what drills are we running at practice today?",
        // Technical, everyday, numbers, short commands
        "The monitor flickered briefly when I plugged in the display cable.",
        "Typing on a mechanical keyboard feels crisp and responsive.",
        "The terminal window stays hidden until you press the shortcut.",
        "Open the browser and navigate to the local documentation server.",
        "The microphone level meter shows a steady green bar during speech.",
        "Audio samples are resampled to sixteen kilohertz mono floating point.",
        "A soft glow from the desk lamp illuminated the cluttered workbench.",
        "Campers hung a bright flashlight inside the tent before midnight.",
        "The candle flickered gently as the evening breeze drifted through.",
        "Shadows danced across the stone courtyard beneath the moonlight.",
        "One two three four five six seven eight nine ten.",
        "Monday Tuesday Wednesday Thursday Friday Saturday Sunday.",
        "Yes, no, maybe, okay, sure, alright, sounds good, never mind, cancel that.",
        "Scroll down, scroll up, go back, close tab, next window, copy that, paste here.",
        "Remind me to pay the electricity bill on the fifteenth of the month.",
        "After running the profiler, we discovered eighty percent of time was in parsing.",
        "Let's schedule a retrospective next Friday to talk about what went well.",
        "The old lighthouse still stands on the rocky point above the bay.",
        "Could you pass the salt and pepper down to this end of the table?",
        "Every Tuesday evening they meet at the park for a five kilometer run.",
        "The software update downloaded quickly over the fiber connection.",
        "I wrote a short note reminding myself to call the dentist in the morning.",
        "The battery on this keyboard lasts almost three months on a single charge.",
        "Can you double check the invoice total and confirm the shipping address?",
    ]

    private let synthesizer: WakeSpeechSynthesizing
    private let extractor: WakeEmbeddingExtracting
    private let store: CustomWakeStore
    private let configuration: Configuration
    private let headTrainer: WakeHeadTraining

    public init(
        synthesizer: WakeSpeechSynthesizing,
        extractor: WakeEmbeddingExtracting,
        store: CustomWakeStore,
        configuration: Configuration = .standard,
        headTrainer: WakeHeadTraining = MLXWakeHeadTrainer()
    ) {
        self.synthesizer = synthesizer
        self.extractor = extractor
        self.store = store
        self.configuration = configuration
        self.headTrainer = headTrainer
    }

    /// Convenience initializer wired to live Kokoro-82M and openWakeWord feature ONNX models.
    public init(
        kokoroDirectory: URL,
        featuresDirectory: URL,
        store: CustomWakeStore,
        configuration: Configuration = .standard
    ) throws {
        self.synthesizer = KokoroWakeSynthesizer(modelDirectory: kokoroDirectory)
        self.extractor = try OpenWakeWordFeatureExtractor(featuresDirectory: featuresDirectory)
        self.store = store
        self.configuration = configuration
        self.headTrainer = MLXWakeHeadTrainer()
    }

    /// Trains a native MLP wake head for `phrase` and saves it into `store`.
    /// Uses any enrolment recordings already saved under `id` in `store`, plus `extraEnrollments`.
    public func train(
        id: String? = nil,
        phrase: String,
        isPreset: Bool = false,
        extraEnrollments: [[Float]] = [],
        onProgress: @Sendable (CustomWakeTrainingProgress) -> Void = { _ in }
    ) async throws -> CustomWakeRecord {
        let advice = WakePhraseAdvice.assess(phrase)
        guard advice.isValid else {
            throw Failure.invalidPhrase(advice.warnings.first ?? "Enter a valid wake phrase.")
        }
        try Task.checkCancellation()

        let cleanPhrase = phrase.trimmingCharacters(in: .whitespacesAndNewlines)
        let modelID = id ?? CustomWakeStore.id(forPhrase: cleanPhrase)
        onProgress(.init(phase: .preparing, progress: 0.02, message: "Preparing training data for “\(cleanPhrase)”…"))

        var rng = SplitMix64(seed: configuration.seed)
        let voices = configuration.voices.isEmpty ? Self.defaultTrainVoices : configuration.voices
        let speeds = configuration.speeds.isEmpty ? [1.0] : configuration.speeds

        // 1. Synthesize positives across voices & speeds (0.02 -> 0.28)
        let totalPos = voices.count * speeds.count
        var posClips: [[Float]] = []
        posClips.reserveCapacity(totalPos)
        var posDone = 0
        var firstPosError: Error?
        for voice in voices {
            for speed in speeds {
                try Task.checkCancellation()
                do {
                    let audio = try await synthesizer.synthesize16k(text: cleanPhrase, voice: voice, speed: speed)
                    if !audio.isEmpty { posClips.append(audio) }
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    if firstPosError == nil { firstPosError = error }
                }
                posDone += 1
                let frac = 0.02 + 0.26 * (Double(posDone) / Double(max(1, totalPos)))
                onProgress(.init(
                    phase: .synthesizingPositives, progress: frac,
                    message: "Synthesizing wake phrase (\(posDone)/\(totalPos))…"))
            }
        }
        if posClips.isEmpty {
            if let firstPosError { throw firstPosError }
            throw Failure.insufficientTrainingData
        }

        let savedEnrollments = store.loadEnrollmentSamples(forID: modelID)
        let allEnrollments = savedEnrollments + extraEnrollments

        // 2. Synthesize automatic phonetic & prefix hard negatives (0.28 -> 0.45)
        let hardTexts = Self.generateHardNegatives(for: cleanPhrase)
        let hardPairs: [(text: String, voice: String, speed: Float)] = hardTexts.enumerated().flatMap { idx, text in
            (0..<2).map { k in
                let voice = voices[(idx * 5 + k * 7) % voices.count]
                let speed: Float = (idx + k).isMultiple(of: 2) ? 0.92 : 1.08
                return (text, voice, speed)
            }
        }
        var hardClips: [[Float]] = []
        hardClips.reserveCapacity(hardPairs.count)
        for (idx, item) in hardPairs.enumerated() {
            try Task.checkCancellation()
            do {
                let audio = try await synthesizer.synthesize16k(text: item.text, voice: item.voice, speed: item.speed)
                if !audio.isEmpty { hardClips.append(audio) }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                // Skip an individual failing negative utterance and keep going.
            }
            let frac = 0.28 + 0.17 * (Double(idx + 1) / Double(max(1, hardPairs.count)))
            onProgress(.init(
                phase: .synthesizingHardNegatives, progress: frac,
                message: "Synthesizing sound-alike negatives (\(idx + 1)/\(hardPairs.count))…"))
        }

        // 3. Load or build shared general negative embeddings cache (0.45 -> 0.60)
        let inputDim = extractor.inputDim
        let (sharedNegWindows, speechContextPool) = try await loadOrBuildSharedNegatives(
            voices: voices, inputDim: inputDim, rng: &rng, onProgress: onProgress)

        // 4. DSP augmentation + feature extraction for positives & hard negatives (0.60 -> 0.82)
        onProgress(.init(phase: .extractingFeatures, progress: 0.60, message: "Augmenting audio and extracting speech features…"))
        let rirs = Self.makeRIRs(count: 10, rng: &rng)
        let contextPool = speechContextPool.isEmpty ? hardClips : speechContextPool

        var posWindows: [[Float]] = []
        var earlyNegWindows: [[Float]] = []

        let totalExtract = posClips.count + allEnrollments.count + hardClips.count
        var extractDone = 0

        for clip in posClips {
            try Task.checkCancellation()
            for rep in 0..<configuration.positiveAugmentations {
                let (full, endSample) = Self.placeInContext(
                    clip, negPool: contextPool, rirs: rirs, augment: rep >= 2, rng: &rng)
                let windows = try await extractor.extractWindows(from: full)
                let fEnd = Int((Double(endSample) / Double(WakeFeaturePipeline.frameSamples)).rounded())
                let lo = max(5, fEnd - 1)
                let hi = min(windows.count, fEnd + 3)
                if lo < hi {
                    for f in lo..<hi { posWindows.append(windows[f]) }
                }
                let earlyHi = max(5, min(windows.count, fEnd - 5))
                if 5 < earlyHi {
                    for f in 5..<earlyHi where Self.uniform(&rng) < 0.35 {
                        earlyNegWindows.append(windows[f])
                    }
                }
            }
            extractDone += 1
            let frac = 0.60 + 0.22 * (Double(extractDone) / Double(max(1, totalExtract)))
            onProgress(.init(phase: .extractingFeatures, progress: frac, message: "Extracting speech features…"))
        }

        for clip in allEnrollments {
            try Task.checkCancellation()
            for rep in 0..<configuration.enrollmentAugmentations {
                let (full, endSample) = Self.placeInContext(
                    clip, negPool: contextPool, rirs: rirs, augment: rep >= 3, rng: &rng)
                let windows = try await extractor.extractWindows(from: full)
                let fEnd = Int((Double(endSample) / Double(WakeFeaturePipeline.frameSamples)).rounded())
                let lo = max(5, fEnd - 1)
                let hi = min(windows.count, fEnd + 3)
                if lo < hi {
                    for f in lo..<hi { posWindows.append(windows[f]) }
                }
            }
            extractDone += 1
        }

        var hardNegWindows: [[Float]] = []
        for clip in hardClips {
            try Task.checkCancellation()
            for rep in 0..<configuration.hardNegativeAugmentations {
                let (full, _) = Self.placeInContext(
                    clip, negPool: contextPool, rirs: rirs, augment: rep >= 1, rng: &rng)
                let windows = try await extractor.extractWindows(from: full)
                if windows.count > 6 {
                    hardNegWindows.append(contentsOf: windows[5...])
                }
            }
            extractDone += 1
            let frac = 0.60 + 0.22 * (Double(extractDone) / Double(max(1, totalExtract)))
            onProgress(.init(phase: .extractingFeatures, progress: frac, message: "Extracting speech features…"))
        }

        guard !posWindows.isEmpty, !(sharedNegWindows.isEmpty && hardNegWindows.isEmpty && earlyNegWindows.isEmpty) else {
            throw Failure.insufficientTrainingData
        }

        // 5. Native MLX 2-pass training with hard-negative mining (0.82 -> 0.96)
        try Task.checkCancellation()
        onProgress(.init(phase: .trainingModel, progress: 0.82, message: "Training neural wake classifier on Apple Silicon…"))

        let weights = try headTrainer.train(
            phrase: cleanPhrase,
            inputDim: inputDim,
            posWindows: posWindows,
            genNegWindows: sharedNegWindows,
            hardNegWindows: hardNegWindows,
            earlyNegWindows: earlyNegWindows,
            configuration: configuration,
            onProgress: onProgress)

        // 6. Save model atomically (0.96 -> 1.00)
        try Task.checkCancellation()
        onProgress(.init(phase: .saving, progress: 0.97, message: "Saving “\(cleanPhrase)” wake model…"))
        let record = try store.saveTrainedModel(
            id: modelID, phrase: cleanPhrase, isPreset: isPreset, weights: weights)
        onProgress(.init(phase: .saving, progress: 1.0, message: "“\(cleanPhrase)” is ready."))
        return record
    }

    // MARK: - Shared Negative Bank Cache

    private func loadOrBuildSharedNegatives(
        voices: [String],
        inputDim: Int,
        rng: inout SplitMix64,
        onProgress: @Sendable (CustomWakeTrainingProgress) -> Void
    ) async throws -> (windows: [[Float]], speechClips: [[Float]]) {
        let cacheURL = store.sharedNegativesCacheURL
        if let cached = Self.loadWindowCache(from: cacheURL, expectedDim: inputDim), !cached.isEmpty {
            onProgress(.init(
                phase: .buildingSharedNegatives, progress: 0.59,
                message: "Loaded cached background speech features (\(cached.count) windows)."))
            return (cached, [])
        }

        let sentences = Self.sharedNegativeSentences
        var speechClips: [[Float]] = []
        speechClips.reserveCapacity(sentences.count)
        for (idx, sentence) in sentences.enumerated() {
            try Task.checkCancellation()
            let voice = voices[idx % voices.count]
            let speed: Float = [0.90, 1.00, 1.12][idx % 3]
            do {
                let audio = try await synthesizer.synthesize16k(text: sentence, voice: voice, speed: speed)
                if !audio.isEmpty { speechClips.append(audio) }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                // Skip an individual failing negative sentence and keep going.
            }
            let frac = 0.45 + 0.10 * (Double(idx + 1) / Double(max(1, sentences.count)))
            onProgress(.init(
                phase: .buildingSharedNegatives, progress: frac,
                message: "Building reusable background speech bank (\(idx + 1)/\(sentences.count))…"))
        }

        let rirs = Self.makeRIRs(count: 8, rng: &rng)
        var windows: [[Float]] = []
        for (idx, clip) in speechClips.enumerated() {
            try Task.checkCancellation()
            for rep in 0..<2 {
                let audio: [Float]
                if rep == 0 {
                    audio = clip
                } else {
                    audio = Self.placeInContext(clip, negPool: speechClips, rirs: rirs, augment: true, rng: &rng).0
                }
                let extracted = try await extractor.extractWindows(from: audio)
                if extracted.count > 6 {
                    windows.append(contentsOf: extracted[5...])
                }
            }
            let frac = 0.55 + 0.04 * (Double(idx + 1) / Double(max(1, speechClips.count)))
            onProgress(.init(
                phase: .buildingSharedNegatives, progress: frac,
                message: "Extracting background speech features…"))
        }

        // Non-speech negatives (white, pink, brown, babble, silence + clicks)
        for kind in NoiseKind.allCases {
            for _ in 0..<4 {
                try Task.checkCancellation()
                let gain = Float(Self.uniform(&rng, in: 0.002...0.22))
                let noise = Self.makeNoise(length: 16_000 * 4, kind: kind, babblePool: speechClips, rng: &rng)
                    .map { $0 * gain }
                let extracted = try await extractor.extractWindows(from: noise)
                if extracted.count > 6 { windows.append(contentsOf: extracted[5...]) }
            }
        }
        var clicks = [Float](repeating: 0, count: 16_000 * 6)
        for _ in 0..<20 {
            let idx = Int(rng.next() % UInt64(clicks.count))
            clicks[idx] = Float(Self.uniform(&rng, in: -0.8...0.8))
        }
        let clickWin = try await extractor.extractWindows(from: clicks)
        if clickWin.count > 6 { windows.append(contentsOf: clickWin[5...]) }

        if !windows.isEmpty {
            try? FileManager.default.createDirectory(
                at: cacheURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? Self.saveWindowCache(windows, dim: inputDim, to: cacheURL)
        }
        return (windows, speechClips)
    }

    private static let cacheMagic: [UInt8] = Array("WNEG".utf8)

    static func saveWindowCache(_ windows: [[Float]], dim: Int, to url: URL) throws {
        var data = Data(capacity: 12 + windows.count * dim * 4)
        data.append(contentsOf: cacheMagic)
        var countLE = UInt32(windows.count).littleEndian
        var dimLE = UInt32(dim).littleEndian
        withUnsafeBytes(of: &countLE) { data.append(contentsOf: $0) }
        withUnsafeBytes(of: &dimLE) { data.append(contentsOf: $0) }
        for row in windows {
            row.withUnsafeBufferPointer { buf in
                for value in buf {
                    var bits = value.bitPattern.littleEndian
                    withUnsafeBytes(of: &bits) { data.append(contentsOf: $0) }
                }
            }
        }
        try data.write(to: url, options: .atomic)
    }

    static func loadWindowCache(from url: URL, expectedDim: Int) -> [[Float]]? {
        guard expectedDim > 0,
              let data = try? Data(contentsOf: url), data.count >= 12,
              Array(data.prefix(4)) == cacheMagic
        else { return nil }
        let countU32 = data.subdata(in: 4..<8).withUnsafeBytes { UInt32(littleEndian: $0.load(as: UInt32.self)) }
        let dimU32 = data.subdata(in: 8..<12).withUnsafeBytes { UInt32(littleEndian: $0.load(as: UInt32.self)) }
        guard let count = Int(exactly: countU32), let dim = Int(exactly: dimU32),
              dim == expectedDim, count > 0 else { return nil }
        let (floats, o1) = count.multipliedReportingOverflow(by: dim)
        let (payloadBytes, o2) = floats.multipliedReportingOverflow(by: 4)
        let (expectedTotal, o3) = 12.addingReportingOverflow(payloadBytes)
        guard !(o1 || o2 || o3), data.count == expectedTotal else { return nil }
        var rows: [[Float]] = []
        rows.reserveCapacity(count)
        data.withUnsafeBytes { raw in
            let base = raw.baseAddress!.advanced(by: 12)
            for r in 0..<count {
                var row = [Float](repeating: 0, count: dim)
                let rowBase = base.advanced(by: r * dim * 4)
                for c in 0..<dim {
                    let bits = rowBase.loadUnaligned(fromByteOffset: c * 4, as: UInt32.self)
                    row[c] = Float(bitPattern: UInt32(littleEndian: bits))
                }
                rows.append(row)
            }
        }
        return rows
    }

    // MARK: - MLX Training Loop

    private final class MLXWakeMLP: Module {
        @ModuleInfo var fc1: Linear
        @ModuleInfo var ln1: LayerNorm
        @ModuleInfo var drop1: Dropout
        @ModuleInfo var fc2: Linear
        @ModuleInfo var ln2: LayerNorm
        @ModuleInfo var drop2: Dropout
        @ModuleInfo var fc3: Linear

        init(inputDim: Int, hiddenDim: Int, dropout: Float = 0.35) {
            self._fc1 = ModuleInfo(wrappedValue: Linear(inputDim, hiddenDim))
            self._ln1 = ModuleInfo(wrappedValue: LayerNorm(dimensions: hiddenDim))
            self._drop1 = ModuleInfo(wrappedValue: Dropout(p: dropout))
            self._fc2 = ModuleInfo(wrappedValue: Linear(hiddenDim, hiddenDim))
            self._ln2 = ModuleInfo(wrappedValue: LayerNorm(dimensions: hiddenDim))
            self._drop2 = ModuleInfo(wrappedValue: Dropout(p: dropout))
            self._fc3 = ModuleInfo(wrappedValue: Linear(hiddenDim, 1))
            super.init()
        }

        func callAsFunction(_ x: MLXArray) -> MLXArray {
            var h = drop1(relu(ln1(fc1(x))))
            h = drop2(relu(ln2(fc2(h))))
            return fc3(h).squeezed(axis: -1)
        }
    }

    static func trainMLXHead(
        phrase: String,
        inputDim: Int,
        posWindows: [[Float]],
        genNegWindows: [[Float]],
        hardNegWindows: [[Float]],
        earlyNegWindows: [[Float]],
        configuration: Configuration,
        onProgress: @Sendable (CustomWakeTrainingProgress) -> Void
    ) throws -> WakeMLPWeights {
        func body() throws -> WakeMLPWeights {
            MLXRandom.seed(configuration.seed)
            var rng = SplitMix64(seed: configuration.seed ^ 0x5A5A_1234)

            let model = MLXWakeMLP(inputDim: inputDim, hiddenDim: configuration.hiddenDim, dropout: 0.35)
            eval(model.parameters())

            let allNeg = genNegWindows + hardNegWindows + earlyNegWindows
            let nGen = genNegWindows.count
            let nHard = hardNegWindows.count

            let vg = valueAndGrad(model: model) { m, arrays in
                let x = arrays[0]
                let y = arrays[1]
                let w = arrays[2]
                let logits = m(x)
                let ySmooth = y * 0.98 + 0.01
                let bce = maximum(logits, MLXArray(Float(0))) - logits * ySmooth
                    + log(MLXArray(Float(1)) + exp(-abs(logits)))
                return [mean(bce * w)]
            }

            func runPass(
                negWeights: [Double], epochs: Int, lrInit: Float,
                progressStart: Double, progressSpan: Double
            ) throws {
                let optimizer = AdamW(learningRate: lrInit, weightDecay: 0.05)
                let nPos = posWindows.count
                let nNeg = allNeg.count
                let cdf = Self.makeCDF(negWeights)
                let batchSize = max(16, configuration.batchSize)

                for ep in 0..<epochs {
                    try Task.checkCancellation()
                    let cosine = 0.5 * (1.0 + cos(Float.pi * Float(ep) / Float(max(1, epochs))))
                    optimizer.learningRate = lrInit * cosine
                    model.train(true)

                    let nNegSample = min(nNeg, max(nPos * 6, 64))
                    var batchIndices: [(isPos: Bool, idx: Int)] = []
                    batchIndices.reserveCapacity(nPos + nNegSample)
                    for i in 0..<nPos { batchIndices.append((true, i)) }
                    for _ in 0..<nNegSample {
                        batchIndices.append((false, Self.sampleIndex(cdf: cdf, rng: &rng)))
                    }
                    // Fisher-Yates shuffle
                    for i in stride(from: batchIndices.count - 1, through: 1, by: -1) {
                        let j = Int(rng.next() % UInt64(i + 1))
                        batchIndices.swapAt(i, j)
                    }

                    var b0 = 0
                    while b0 < batchIndices.count {
                        let b1 = min(batchIndices.count, b0 + batchSize)
                        let count = b1 - b0
                        var xFlat = [Float]()
                        xFlat.reserveCapacity(count * inputDim)
                        var yArr = [Float]()
                        yArr.reserveCapacity(count)
                        var wArr = [Float]()
                        wArr.reserveCapacity(count)
                        for k in b0..<b1 {
                            let item = batchIndices[k]
                            if item.isPos {
                                xFlat.append(contentsOf: posWindows[item.idx])
                                yArr.append(1)
                                wArr.append(1)
                            } else {
                                xFlat.append(contentsOf: allNeg[item.idx])
                                yArr.append(0)
                                wArr.append(configuration.fpWeight)
                            }
                        }
                        let xBase = MLXArray(xFlat, [count, inputDim])
                        let noise = MLXRandom.normal([count, inputDim]) * Float(0.03)
                        let x = xBase + noise
                        let y = MLXArray(yArr, [count])
                        let w = MLXArray(wArr, [count])
                        let (losses, grads) = vg(model, [x, y, w])
                        optimizer.update(model: model, gradients: grads)
                        eval(model, optimizer, losses[0])
                        b0 = b1
                    }

                    let frac = progressStart + progressSpan * (Double(ep + 1) / Double(max(1, epochs)))
                    onProgress(.init(
                        phase: .trainingModel, progress: frac,
                        message: "Training classifier (epoch \(ep + 1)/\(epochs))…"))
                }
            }

            // Pass 1: base sampling weights (hard negatives 3x, early prefix 2x)
            var baseWeights = [Double](repeating: 1.0, count: allNeg.count)
            for i in nGen..<(nGen + nHard) { baseWeights[i] = 3.0 }
            for i in (nGen + nHard)..<allNeg.count { baseWeights[i] = 2.0 }
            try runPass(
                negWeights: baseWeights, epochs: configuration.pass1Epochs, lrInit: 1.5e-3,
                progressStart: 0.82, progressSpan: 0.07)

            // Hard-negative mining across all training negatives
            model.train(false)
            var minedWeights = baseWeights
            let evalBatch = 512
            var b0 = 0
            while b0 < allNeg.count {
                try Task.checkCancellation()
                let b1 = min(allNeg.count, b0 + evalBatch)
                let count = b1 - b0
                var flat = [Float]()
                flat.reserveCapacity(count * inputDim)
                for k in b0..<b1 { flat.append(contentsOf: allNeg[k]) }
                let probs = sigmoid(model(MLXArray(flat, [count, inputDim])))
                eval(probs)
                let values = probs.asArray(Float.self)
                for (offset, p) in values.enumerated() {
                    if p > 0.05 { minedWeights[b0 + offset] *= 10.0 }
                    if p > 0.25 { minedWeights[b0 + offset] *= 5.0 }
                }
                b0 = b1
            }

            // Pass 2: hard-mined fine-tuning
            try runPass(
                negWeights: minedWeights, epochs: configuration.pass2Epochs, lrInit: 4e-4,
                progressStart: 0.89, progressSpan: 0.07)

            // Extract weights to pure-Swift WakeMLPWeights
            model.train(false)
            let fc1W = model.fc1.weight.asType(.float32)
            let fc1B = (model.fc1.bias ?? MLXArray.zeros([configuration.hiddenDim])).asType(.float32)
            let ln1W = (model.ln1.weight ?? MLXArray.ones([configuration.hiddenDim])).asType(.float32)
            let ln1B = (model.ln1.bias ?? MLXArray.zeros([configuration.hiddenDim])).asType(.float32)
            let fc2W = model.fc2.weight.asType(.float32)
            let fc2B = (model.fc2.bias ?? MLXArray.zeros([configuration.hiddenDim])).asType(.float32)
            let ln2W = (model.ln2.weight ?? MLXArray.ones([configuration.hiddenDim])).asType(.float32)
            let ln2B = (model.ln2.bias ?? MLXArray.zeros([configuration.hiddenDim])).asType(.float32)
            let fc3W = model.fc3.weight.asType(.float32)
            let fc3B = (model.fc3.bias ?? MLXArray.zeros([1])).asType(.float32)
            eval(fc1W, fc1B, ln1W, ln1B, fc2W, fc2B, ln2W, ln2B, fc3W, fc3B)

            return try WakeMLPWeights(
                phrase: phrase,
                inputDim: inputDim,
                hiddenDim: configuration.hiddenDim,
                recommendedThreshold: 0.70,
                fc1Weight: fc1W.asArray(Float.self),
                fc1Bias: fc1B.asArray(Float.self),
                ln1Weight: ln1W.asArray(Float.self),
                ln1Bias: ln1B.asArray(Float.self),
                fc2Weight: fc2W.asArray(Float.self),
                fc2Bias: fc2B.asArray(Float.self),
                ln2Weight: ln2W.asArray(Float.self),
                ln2Bias: ln2B.asArray(Float.self),
                fc3Weight: fc3W.asArray(Float.self),
                fc3Bias: fc3B.asArray(Float.self).first ?? 0)
        }

        if let device = configuration.device {
            return try Device.withDefaultDevice(device) { try body() }
        }
        return try body()
    }

    // MARK: - Automatic Misaki Phonetic Hard Negatives

    /// Generates phrase-specific hard negatives: prefix/suffix variants plus real English words
    /// with small phoneme edit distance to the phrase's final word from Misaki's `us_gold.json`.
    public static func generateHardNegatives(for phrase: String, limit: Int = 30) -> [String] {
        let words = TriggerPhrase.words(phrase)
        guard let first = words.first, let last = words.last else { return [] }
        var hard: [String] = [
            first,
            last,
            "this \(last)", "that \(last)", "your \(last)", "our \(last)",
            "old \(last)", "new \(last)", "use \(last)", "about \(last)",
        ]
        if words.count > 1 {
            let prefix = words.dropLast().joined(separator: " ")
            for neighbor in phoneticNeighbors(of: last, limit: max(0, limit - hard.count)) {
                hard.append("\(prefix) \(neighbor)")
            }
        }
        // Fallback filler phrases if the word wasn't in the lexicon
        let fallbacks = [
            "\(first) there", "\(first) friend", "\(first) everyone", "\(first) listen",
            "\(first) calendar", "\(first) terminal", "\(first) camera", "\(first) morning",
            "\(first) partner", "\(first) speaker", "\(first) monitor", "\(first) window",
        ]
        for fb in fallbacks where hard.count < limit { hard.append(fb) }

        var seen: Set<String> = [TriggerPhrase.normalize(phrase)]
        var unique: [String] = []
        for item in hard {
            let key = TriggerPhrase.normalize(item)
            if !key.isEmpty, seen.insert(key).inserted {
                unique.append(item)
            }
        }
        return Array(unique.prefix(limit))
    }

    static func phoneticNeighbors(of word: String, limit: Int) -> [String] {
        guard limit > 0, let lexicon = loadMisakiLexicon(),
              let target = lexicon[word.lowercased()]
        else { return [] }
        let targetChars = Array(target)
        var candidates: [(dist: Int, word: String)] = []
        for (candidate, pron) in lexicon {
            guard candidate != word.lowercased(),
                  abs(pron.count - targetChars.count) <= 3
            else { continue }
            let d = levenshtein(targetChars, Array(pron))
            if d >= 1 && d <= 3 {
                candidates.append((d, candidate))
            }
        }
        candidates.sort { lhs, rhs in
            if lhs.dist != rhs.dist { return lhs.dist < rhs.dist }
            return lhs.word < rhs.word
        }
        return Array(candidates.prefix(limit).map(\.word))
    }

    private static func loadMisakiLexicon() -> [String: String]? {
        let searchBundles: [Bundle] = [Bundle(for: G2P.self), Bundle.main] + Bundle.allBundles
        var jsonURL: URL?
        for bundle in searchBundles {
            if let direct = bundle.url(forResource: "us_gold", withExtension: "json") {
                jsonURL = direct
                break
            }
            if let nested = bundle.url(forResource: "Misaki_Misaki", withExtension: "bundle")
                .flatMap({ Bundle(url: $0)?.url(forResource: "us_gold", withExtension: "json") }) {
                jsonURL = nested
                break
            }
        }
        guard let url = jsonURL,
              let data = try? Data(contentsOf: url),
              let raw = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return nil }
        var map: [String: String] = [:]
        map.reserveCapacity(raw.count)
        for (word, value) in raw {
            guard word.allSatisfy({ $0 >= "a" && $0 <= "z" }), word.count >= 3 else { continue }
            if let s = value as? String {
                map[word] = s
            } else if let dict = value as? [String: Any],
                      let def = (dict["DEFAULT"] as? String) ?? dict.values.compactMap({ $0 as? String }).first {
                map[word] = def
            }
        }
        return map
    }

    private static func levenshtein(_ a: [Character], _ b: [Character]) -> Int {
        var prev = Array(0...b.count)
        for ca in a {
            var cur = [prev[0] + 1]
            cur.reserveCapacity(b.count + 1)
            for (j, cb) in b.enumerated() {
                cur.append(min(prev[j + 1] + 1, cur[j] + 1, prev[j] + (ca == cb ? 0 : 1)))
            }
            prev = cur
        }
        return prev[b.count]
    }

    // MARK: - Pure-DSP Augmentation (matched zero / room-tone / speech contexts)

    enum NoiseKind: CaseIterable { case white, pink, brown, babble }

    static func placeInContext(
        _ clip: [Float],
        negPool: [[Float]],
        rirs: [[Float]],
        augment: Bool,
        rng: inout SplitMix64
    ) -> ([Float], Int) {
        let (s, e) = trimSilence(clip)
        var core = e > s ? Array(clip[s..<e]) : clip
        var dryLen = core.count

        if augment {
            // Mild speed/pitch perturbation via linear resampling (0.92x..1.08x)
            if uniform(&rng) < 0.45 {
                let factor = uniform(&rng, in: 0.92...1.08)
                let newLen = max(1600, Int((Double(core.count) / factor).rounded()))
                core = linearResample(core, toCount: newLen)
            }
            dryLen = core.count

            // Synthetic room reverb via short FIR convolution
            if uniform(&rng) < 0.55, !rirs.isEmpty {
                let ir = rirs[Int(rng.next() % UInt64(rirs.count))]
                let wet = convolve(core, ir: ir, extraTail: 1600)
                let mix = Float(uniform(&rng, in: 0.25...0.75))
                let dry = core + [Float](repeating: 0, count: max(0, wet.count - core.count))
                core = zip(wet, dry).map { mix * $0 + (1 - mix) * $1 }
            }

            // Simple one-pole high-pass / low-pass microphone EQ tilt
            if uniform(&rng) < 0.35 {
                if uniform(&rng) < 0.5 {
                    core = onePoleHighPass(core, alpha: Float(uniform(&rng, in: 0.90...0.97)))
                } else {
                    core = onePoleLowPass(core, alpha: Float(uniform(&rng, in: 0.35...0.75)))
                }
            }

            // Random gain (-24 dB .. -6 dB RMS)
            let curRMS = rms(core)
            let targetRMS = Float(pow(10.0, uniform(&rng, in: -24.0 ... -6.0) / 20.0))
            if curRMS > 1e-6 {
                var scale = targetRMS / curRMS
                vDSP_vsmul(core, 1, &scale, &core, 1, vDSP_Length(core.count))
            }

            // Additive noise (6..26 dB SNR)
            if uniform(&rng) < 0.65 {
                let kinds = NoiseKind.allCases
                let kind = kinds[Int(rng.next() % UInt64(kinds.count))]
                let noise = makeNoise(length: core.count, kind: kind, babblePool: negPool, rng: &rng)
                let snr = uniform(&rng, in: 6.0...26.0)
                let noiseScale = targetRMS / Float(pow(10.0, snr / 20.0))
                for i in 0..<core.count {
                    core[i] = max(-1, min(1, core[i] + noise[i] * noiseScale))
                }
            }
        } else {
            let curRMS = rms(core)
            let targetRMS = Float(pow(10.0, uniform(&rng, in: -22.0 ... -10.0) / 20.0))
            if curRMS > 1e-6 {
                let scale = targetRMS / curRMS
                core = core.map { max(-1, min(1, $0 * scale)) }
            }
        }

        // Matched context distribution (35% digital zero, 35% room tone, 30% speech)
        func context(_ length: Int, mode: Double) -> [Float] {
            if mode < 0.35 {
                return [Float](repeating: 0, count: length)
            } else if mode < 0.70 || negPool.isEmpty {
                let amp = Float(uniform(&rng, in: 0.0005...0.008))
                return makeNoise(length: length, kind: .pink, babblePool: nil, rng: &rng).map { $0 * amp }
            } else {
                let src = negPool[Int(rng.next() % UInt64(negPool.count))]
                let gain = Float(uniform(&rng, in: 0.3...1.0))
                if src.count >= length {
                    let off = Int(rng.next() % UInt64(src.count - length + 1))
                    return src[off..<(off + length)].map { $0 * gain }
                }
                return [Float](repeating: 0, count: length - src.count) + src.map { $0 * gain }
            }
        }

        let leadMode = uniform(&rng)
        let trailMode = uniform(&rng)
        var lead = context(Int(uniform(&rng, in: 0.9...1.8) * 16_000), mode: leadMode)
        if leadMode >= 0.70 {
            lead.append(contentsOf: repeatElement(0, count: Int(uniform(&rng, in: 0.05...0.25) * 16_000)))
        }
        var trail = context(Int(uniform(&rng, in: 0.7...1.3) * 16_000), mode: trailMode)
        if trailMode >= 0.70 {
            trail.insert(contentsOf: repeatElement(0, count: Int(uniform(&rng, in: 0.03...0.20) * 16_000)), at: 0)
        }

        var full = [Float]()
        full.reserveCapacity(lead.count + core.count + trail.count)
        full.append(contentsOf: lead)
        full.append(contentsOf: core)
        full.append(contentsOf: trail)
        return (full, lead.count + dryLen)
    }

    static func trimSilence(_ x: [Float], thresh: Float = 0.01, pad: Int = 480) -> (Int, Int) {
        let win = 160
        let n = x.count / win
        guard n > 0 else { return (0, x.count) }
        var peak: Float = 0
        var levels = [Float](repeating: 0, count: n)
        for i in 0..<n {
            var sumSq: Float = 0
            let start = i * win
            for j in start..<(start + win) { sumSq += x[j] * x[j] }
            let r = sqrt(sumSq / Float(win))
            levels[i] = r
            if r > peak { peak = r }
        }
        guard peak >= 1e-5 else { return (0, x.count) }
        let cutoff = max(thresh, peak * 0.05)
        guard let first = levels.firstIndex(where: { $0 >= cutoff }),
              let last = levels.lastIndex(where: { $0 >= cutoff })
        else { return (0, x.count) }
        return (max(0, first * win - pad), min(x.count, (last + 1) * win + pad))
    }

    static func makeRIRs(count: Int, rng: inout SplitMix64) -> [[Float]] {
        var rirs: [[Float]] = []
        rirs.reserveCapacity(count)
        for _ in 0..<count {
            // Compact 120–260 ms impulse response (fast convolution, realistic small-room reverb)
            let rt60 = uniform(&rng, in: 0.12...0.26)
            let length = Int(rt60 * 16_000)
            var ir = [Float](repeating: 0, count: length)
            for i in 0..<length {
                let t = Double(i) / 16_000.0
                let decay = Float(exp(-6.9078 * t / rt60))
                ir[i] = gaussian(&rng) * decay
            }
            ir[0] = 1.0
            for _ in 0..<4 {
                let d = Int(uniform(&rng, in: 0.005...0.035) * 16_000)
                if d < length {
                    ir[d] += Float(uniform(&rng, in: 0.15...0.45)) * (rng.next().isMultiple(of: 2) ? 1 : -1)
                }
            }
            ir = onePoleLowPass(ir, alpha: 0.5)
            var energy: Float = 0
            vDSP_svesq(ir, 1, &energy, vDSP_Length(ir.count))
            var invNorm = 1 / sqrt(energy + 1e-8)
            vDSP_vsmul(ir, 1, &invNorm, &ir, 1, vDSP_Length(ir.count))
            rirs.append(ir)
        }
        return rirs
    }

    static func makeNoise(length: Int, kind: NoiseKind, babblePool: [[Float]]?, rng: inout SplitMix64) -> [Float] {
        guard length > 0 else { return [] }
        var out = [Float](repeating: 0, count: length)
        switch kind {
        case .white:
            for i in 0..<length { out[i] = gaussian(&rng) }
        case .pink:
            // Paul Kellet 3-pole pink filter approximation
            var b0: Float = 0, b1: Float = 0, b2: Float = 0
            for i in 0..<length {
                let w = gaussian(&rng)
                b0 = 0.99765 * b0 + w * 0.0990460
                b1 = 0.96300 * b1 + w * 0.2965164
                b2 = 0.57000 * b2 + w * 1.0526913
                out[i] = b0 + b1 + b2 + w * 0.1848
            }
        case .brown:
            var acc: Float = 0
            for i in 0..<length {
                acc = acc * 0.99 + gaussian(&rng) * 0.1
                out[i] = acc
            }
        case .babble:
            if let pool = babblePool, !pool.isEmpty {
                for _ in 0..<3 {
                    let clip = pool[Int(rng.next() % UInt64(pool.count))]
                    guard !clip.isEmpty else { continue }
                    let off = Int(rng.next() % UInt64(clip.count))
                    for i in 0..<length { out[i] += clip[(off + i) % clip.count] }
                }
            } else {
                for i in 0..<length { out[i] = gaussian(&rng) }
            }
        }
        let r = rms(out)
        if r > 1e-6 {
            var inv = 1 / r
            vDSP_vsmul(out, 1, &inv, &out, 1, vDSP_Length(length))
        }
        return out
    }

    private static func convolve(_ x: [Float], ir: [Float], extraTail: Int) -> [Float] {
        guard !x.isEmpty, !ir.isEmpty else { return x }
        let outLen = x.count + min(extraTail, ir.count)
        let padLeft = ir.count - 1
        var padded = [Float](repeating: 0, count: padLeft + outLen)
        padded.replaceSubrange(padLeft..<(padLeft + x.count), with: x)
        var result = [Float](repeating: 0, count: outLen)
        let reversedIR = Array(ir.reversed())
        vDSP_conv(padded, 1, reversedIR, 1, &result, 1, vDSP_Length(outLen), vDSP_Length(ir.count))
        return result
    }

    private static func linearResample(_ x: [Float], toCount n: Int) -> [Float] {
        guard x.count > 1, n > 1 else { return x }
        var out = [Float](repeating: 0, count: n)
        let step = Float(x.count - 1) / Float(n - 1)
        for i in 0..<n {
            let pos = Float(i) * step
            let idx = Int(pos)
            let frac = pos - Float(idx)
            let a = x[idx]
            let b = x[min(x.count - 1, idx + 1)]
            out[i] = a + (b - a) * frac
        }
        return out
    }

    private static func onePoleLowPass(_ x: [Float], alpha: Float) -> [Float] {
        var out = [Float](repeating: 0, count: x.count)
        var prev: Float = 0
        for i in 0..<x.count {
            prev = alpha * x[i] + (1 - alpha) * prev
            out[i] = prev
        }
        return out
    }

    private static func onePoleHighPass(_ x: [Float], alpha: Float) -> [Float] {
        var out = [Float](repeating: 0, count: x.count)
        var prevY: Float = 0
        var prevX: Float = 0
        for i in 0..<x.count {
            prevY = alpha * (prevY + x[i] - prevX)
            prevX = x[i]
            out[i] = prevY
        }
        return out
    }

    private static func rms(_ x: [Float]) -> Float {
        guard !x.isEmpty else { return 0 }
        var sumSq: Float = 0
        vDSP_svesq(x, 1, &sumSq, vDSP_Length(x.count))
        return sqrt(sumSq / Float(x.count))
    }

    // MARK: - Random & Sampling Helpers

    private static func uniform(_ rng: inout SplitMix64, in range: ClosedRange<Double> = 0...1) -> Double {
        let u = Double(rng.next() >> 11) / Double(1 << 53)
        return range.lowerBound + u * (range.upperBound - range.lowerBound)
    }

    private static func gaussian(_ rng: inout SplitMix64) -> Float {
        let u1 = max(1e-12, uniform(&rng))
        let u2 = uniform(&rng)
        return Float(sqrt(-2.0 * log(u1)) * cos(2.0 * Double.pi * u2))
    }

    private static func makeCDF(_ weights: [Double]) -> [Double] {
        var cdf = [Double](repeating: 0, count: weights.count)
        var acc = 0.0
        for i in 0..<weights.count {
            acc += max(0, weights[i])
            cdf[i] = acc
        }
        if acc > 0 {
            for i in 0..<cdf.count { cdf[i] /= acc }
        }
        return cdf
    }

    private static func sampleIndex(cdf: [Double], rng: inout SplitMix64) -> Int {
        guard !cdf.isEmpty else { return 0 }
        let target = uniform(&rng)
        var lo = 0
        var hi = cdf.count - 1
        while lo < hi {
            let mid = (lo + hi) / 2
            if cdf[mid] < target { lo = mid + 1 } else { hi = mid }
        }
        return lo
    }
}
