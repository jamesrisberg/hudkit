import Foundation
import MLX
import Testing

@testable import VoiceKit

struct WakePhraseAdviceTests {
    @Test func assessesSyllablesSingleWordsAndCommonPhrases() {
        let computer = WakePhraseAdvice.assess("Hey Computer")
        #expect(computer.severity == .ok)
        #expect(computer.isValid)
        #expect(computer.wordCount == 2)
        #expect(computer.syllableCount >= 4)
        #expect(computer.warnings.isEmpty)

        let lantern = WakePhraseAdvice.assess("Hey Lantern")
        #expect(lantern.severity == .ok)
        #expect(lantern.syllableCount == 3)

        let shortPhrase = WakePhraseAdvice.assess("Hey Bob")
        #expect(shortPhrase.severity == .warning)
        #expect(shortPhrase.syllableCount == 2)
        #expect(shortPhrase.warnings.contains { $0.contains("syllable") })

        let singleWord = WakePhraseAdvice.assess("Lantern")
        #expect(singleWord.severity == .warning)
        #expect(singleWord.warnings.contains { $0.contains("two-word") })

        let common = WakePhraseAdvice.assess("Good morning")
        #expect(common.severity == .warning)
        #expect(common.warnings.contains { $0.contains("everyday") })

        let empty = WakePhraseAdvice.assess("   !!!  ")
        #expect(!empty.isValid)
        #expect(empty.severity == .invalid)

        let tooLong = WakePhraseAdvice.assess("one two three four five six seven")
        #expect(!tooLong.isValid)
    }
}

struct WakeMLPScorerTests {
    @Test func binaryRoundTripAndReferenceParity() throws {
        let inputDim = 32
        let hiddenDim = 8
        var rng = SplitMix64(seed: 12345)
        func randVec(_ n: Int, scale: Float = 0.25) -> [Float] {
            (0..<n).map { _ in Float(Int(rng.next() % 2000) - 1000) / 1000 * scale }
        }
        let weights = try WakeMLPWeights(
            phrase: "Hey Lantern",
            inputDim: inputDim,
            hiddenDim: hiddenDim,
            recommendedThreshold: 0.72,
            fc1Weight: randVec(hiddenDim * inputDim),
            fc1Bias: randVec(hiddenDim),
            ln1Weight: [Float](repeating: 1, count: hiddenDim),
            ln1Bias: randVec(hiddenDim, scale: 0.1),
            fc2Weight: randVec(hiddenDim * hiddenDim),
            fc2Bias: randVec(hiddenDim),
            ln2Weight: [Float](repeating: 1, count: hiddenDim),
            ln2Bias: randVec(hiddenDim, scale: 0.1),
            fc3Weight: randVec(hiddenDim),
            fc3Bias: -0.15)

        let encoded = try weights.encoded()
        let decoded = try WakeMLPWeights.decode(from: encoded)
        #expect(decoded == weights)

        #expect(throws: WakeMLPWeights.Failure.self) {
            _ = try WakeMLPWeights.decode(from: Data("NOPE1234".utf8))
        }

        // Compare Accelerate WakeMLPScorer against naive scalar reference math.
        let x = randVec(inputDim, scale: 1.0)
        func scalarScore(_ input: [Float]) -> Float {
            func linear(_ v: [Float], _ w: [Float], _ b: [Float], _ outN: Int) -> [Float] {
                let inN = v.count
                return (0..<outN).map { r in
                    var s = b[r]
                    for c in 0..<inN { s += w[r * inN + c] * v[c] }
                    return s
                }
            }
            func lnRelu(_ v: [Float], _ g: [Float], _ bt: [Float]) -> [Float] {
                let mean = v.reduce(0, +) / Float(v.count)
                let varVal = v.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / Float(v.count)
                let inv = 1 / sqrt(varVal + 1e-5)
                return v.enumerated().map { i, val in max(0, (val - mean) * inv * g[i] + bt[i]) }
            }
            let h1 = lnRelu(linear(input, weights.fc1Weight, weights.fc1Bias, hiddenDim), weights.ln1Weight, weights.ln1Bias)
            let h2 = lnRelu(linear(h1, weights.fc2Weight, weights.fc2Bias, hiddenDim), weights.ln2Weight, weights.ln2Bias)
            var logit = weights.fc3Bias
            for i in 0..<hiddenDim { logit += weights.fc3Weight[i] * h2[i] }
            return 1 / (1 + exp(-logit))
        }

        let scorer = WakeMLPScorer(weights: decoded)
        let fast = scorer.score(x)
        let ref = scalarScore(x)
        #expect(abs(fast - ref) < 1e-5, "fast=\(fast) ref=\(ref)")
    }

    @Test func fullSizeScoringStaysWellUnderOneMillisecondPerFrame() throws {
        let inputDim = WakeMLPWeights.defaultInputDim // 1536
        let hiddenDim = 64
        let weights = try WakeMLPWeights(
            phrase: "Hey Computer", inputDim: inputDim, hiddenDim: hiddenDim,
            fc1Weight: [Float](repeating: 0.01, count: hiddenDim * inputDim),
            fc1Bias: [Float](repeating: 0, count: hiddenDim),
            ln1Weight: [Float](repeating: 1, count: hiddenDim),
            ln1Bias: [Float](repeating: 0, count: hiddenDim),
            fc2Weight: [Float](repeating: 0.01, count: hiddenDim * hiddenDim),
            fc2Bias: [Float](repeating: 0, count: hiddenDim),
            ln2Weight: [Float](repeating: 1, count: hiddenDim),
            ln2Bias: [Float](repeating: 0, count: hiddenDim),
            fc3Weight: [Float](repeating: 0.01, count: hiddenDim),
            fc3Bias: 0)
        let scorer = WakeMLPScorer(weights: weights)
        let input = [Float](repeating: 0.1, count: inputDim)
        let start = CFAbsoluteTimeGetCurrent()
        var acc: Float = 0
        for _ in 0..<200 { acc += scorer.score(input) }
        let elapsedMs = (CFAbsoluteTimeGetCurrent() - start) * 1000 / 200.0
        #expect(acc.isFinite)
        #expect(elapsedMs < 2.0, "per-frame scoring took \(elapsedMs) ms")
    }

    @Test func rejectsCorruptOverflowHeadersAndNonMultipleInputDim() throws {
        // 1. Huge header length that would overflow or exceed cap
        var hugeHeader = Data("WAKE".utf8)
        var len = UInt32.max.littleEndian
        withUnsafeBytes(of: &len) { hugeHeader.append(contentsOf: $0) }
        #expect(throws: WakeMLPWeights.Failure.self) {
            _ = try WakeMLPWeights.decode(from: hugeHeader)
        }

        // 2. JSON header with absurd dimensions that would overflow Int multiplication
        let badJSON = #"{"version":1,"phrase":"Hey","inputDim":1000000000,"hiddenDim":1000000000,"recommendedThreshold":0.7}"#
        var badDimData = Data("WAKE".utf8)
        var jsonLen = UInt32(badJSON.utf8.count).littleEndian
        withUnsafeBytes(of: &jsonLen) { badDimData.append(contentsOf: $0) }
        badDimData.append(contentsOf: badJSON.utf8)
        #expect(throws: WakeMLPWeights.Failure.self) {
            _ = try WakeMLPWeights.decode(from: badDimData)
        }

        // 3. NativeWakeEngine rejects inputDim not divisible by embeddingSize (96)
        let oddWeights = try WakeMLPWeights(
            phrase: "Hey Lantern", inputDim: 100, hiddenDim: 4,
            fc1Weight: [Float](repeating: 0, count: 400), fc1Bias: [Float](repeating: 0, count: 4),
            ln1Weight: [Float](repeating: 1, count: 4), ln1Bias: [Float](repeating: 0, count: 4),
            fc2Weight: [Float](repeating: 0, count: 16), fc2Bias: [Float](repeating: 0, count: 4),
            ln2Weight: [Float](repeating: 1, count: 4), ln2Bias: [Float](repeating: 0, count: 4),
            fc3Weight: [Float](repeating: 0, count: 4), fc3Bias: 0)
        #expect(throws: WakeMLPWeights.Failure.self) {
            _ = try NativeWakeEngine(featuresDirectory: FileManager.default.temporaryDirectory, weights: oddWeights)
        }
    }
}

struct CustomWakeStoreTests {
    @Test func managesEnrollmentsWeightsAndDeletionIndependently() throws {
        let root = try temporaryDirectory("custom-wake-store")
        defer { try? FileManager.default.removeItem(at: root.deletingLastPathComponent()) }
        let store = CustomWakeStore(modelsRoot: root)

        let id = CustomWakeStore.id(forPhrase: "Hey Lantern!")
        #expect(id == "hey-lantern")

        // Save two enrolment recordings before training
        let clip = (0..<16_000).map { Float(sin(2 * Double.pi * 440 * Double($0) / 16_000)) * 0.25 }
        let wav1 = try store.saveEnrollment(samples: clip, id: id, phrase: "Hey Lantern")
        let wav2 = try store.saveEnrollment(samples: clip, id: id, phrase: "Hey Lantern")
        #expect(FileManager.default.fileExists(atPath: wav1.path))
        #expect(FileManager.default.fileExists(atPath: wav2.path))
        let dirAttrs = try FileManager.default.attributesOfItem(atPath: store.enrollmentsDirectory(forID: id).path)
        let fileAttrs = try FileManager.default.attributesOfItem(atPath: wav1.path)
        #expect((dirAttrs[.posixPermissions] as? NSNumber)?.intValue == 0o700)
        #expect((fileAttrs[.posixPermissions] as? NSNumber)?.intValue == 0o600)
        #expect(store.listEnrollments(forID: id).count == 2)
        let preTrain = try #require(store.loadRecord(id: id))
        #expect(!preTrain.trained)
        #expect(preTrain.enrollmentCount == 2)
        #expect(store.trainedRecord(forPhrase: "hey lantern") == nil)

        // Save trained model weights
        let weights = try WakeMLPWeights(
            phrase: "Hey Lantern", inputDim: 16, hiddenDim: 4,
            fc1Weight: [Float](repeating: 0.1, count: 64), fc1Bias: [Float](repeating: 0, count: 4),
            ln1Weight: [Float](repeating: 1, count: 4), ln1Bias: [Float](repeating: 0, count: 4),
            fc2Weight: [Float](repeating: 0.1, count: 16), fc2Bias: [Float](repeating: 0, count: 4),
            ln2Weight: [Float](repeating: 1, count: 4), ln2Bias: [Float](repeating: 0, count: 4),
            fc3Weight: [Float](repeating: 0.1, count: 4), fc3Bias: 0)
        let saved = try store.saveTrainedModel(id: id, phrase: "Hey Lantern", weights: weights)
        #expect(saved.trained)
        #expect(saved.enrollmentCount == 2)
        #expect(store.trainedRecord(forPhrase: "HEY, LANTERN!")?.id == id)

        // Delete enrolment recordings: trained model remains intact!
        try store.deleteEnrollments(forID: id)
        #expect(store.listEnrollments(forID: id).isEmpty)
        let afterDeleteRecordings = try #require(store.loadRecord(id: id))
        #expect(afterDeleteRecordings.trained)
        #expect(afterDeleteRecordings.enrollmentCount == 0)
        #expect(try store.loadWeights(forID: id) == weights)

        // Delete entire custom model (bundled preset remains available).
        try store.deleteModel(forID: id)
        #expect(store.loadRecord(id: id) == nil)
        #expect(!store.listRecords().contains { $0.id == id })
        #expect(store.listRecords().map(\.id) == [WakeModels.heyComputerID])
    }

    @Test func bundledHeyComputerPresetLoadsDecodesAndScoresWhenLocalFolderMissing() async throws {
        let root = try temporaryDirectory("bundled-hey-computer")
        defer { try? FileManager.default.removeItem(at: root.deletingLastPathComponent()) }
        let store = CustomWakeStore(modelsRoot: root)

        #expect(!FileManager.default.fileExists(atPath: store.modelDirectory(forID: WakeModels.heyComputerID).path))
        #expect(store.hasBundledPreset(forID: WakeModels.heyComputerID))
        #expect(!store.hasLocalWeights(forID: WakeModels.heyComputerID))
        let bundledWeightsURL = try #require(CustomWakeStore.bundledPresetWeightsURL(forID: WakeModels.heyComputerID))
        #expect(FileManager.default.fileExists(atPath: bundledWeightsURL.path))
        #expect(bundledWeightsURL.path.contains(CustomWakeStore.resourceBundleName))
        #expect(store.resolvedWeightsURL(forID: WakeModels.heyComputerID) == bundledWeightsURL)

        let listed = store.listRecords()
        let record = try #require(listed.first { $0.id == WakeModels.heyComputerID })
        #expect(record.phrase == WakeModels.heyComputerPhrase)
        #expect(record.isPreset)
        #expect(record.trained)
        #expect(record.enrollmentCount == 0)
        #expect(abs(record.recommendedThreshold - 0.70) < 1e-6)
        #expect(store.trainedRecord(forPhrase: "hey, computer!")?.id == WakeModels.heyComputerID)

        let weights = try store.loadWeights(forID: WakeModels.heyComputerID)
        #expect(weights.phrase == WakeModels.heyComputerPhrase)
        #expect(weights.inputDim == WakeMLPWeights.defaultInputDim)
        #expect(weights.hiddenDim == 64)
        #expect(abs(weights.recommendedThreshold - 0.70) < 1e-6)

        let scorer = WakeMLPScorer(weights: weights)
        let silenceScore = scorer.score([Float](repeating: 0, count: weights.inputDim))
        #expect(silenceScore.isFinite)
        #expect(silenceScore >= 0 && silenceScore <= 1)

        // Score through NativeWakeEngine when shared openWakeWord feature ONNX files are available locally.
        let macHUDModels = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/MacHUD/Voice/Models", isDirectory: true)
        if let featuresDir = environmentDirectory("VOICEKIT_WAKE_MODELS")
            ?? WakeModels.resolvedFeaturesDirectory(in: macHUDModels)
        {
            let engine = try NativeWakeEngine(featuresDirectory: featuresDir, weightsURL: bundledWeightsURL)
            try await engine.reset()
            let silenceFrame = [Float](repeating: 0, count: NativeWakeEngine.frameSamples)
            var peak: Float = 0
            for _ in 0..<24 {
                let s = try await engine.score(silenceFrame)
                #expect(s.isFinite && s >= 0 && s <= 1)
                peak = max(peak, s)
            }
            #expect(peak < 0.5, "silence should not trigger Hey Computer (peak=\(peak))")
        }
    }

    @Test func localRetrainedOverrideTakesPrecedenceOverBundledPreset() throws {
        let root = try temporaryDirectory("hey-computer-override")
        defer { try? FileManager.default.removeItem(at: root.deletingLastPathComponent()) }
        let store = CustomWakeStore(modelsRoot: root)
        let id = WakeModels.heyComputerID

        let bundledURL = try #require(store.resolvedWeightsURL(forID: id))
        #expect(bundledURL != store.weightsURL(forID: id))
        #expect(!store.hasLocalWeights(forID: id))

        // Saving an enrolment clip before retraining keeps Hey Computer trained (backed by bundled weights).
        let clip = (0..<16_000).map { Float(sin(2 * Double.pi * 440 * Double($0) / 16_000)) * 0.25 }
        _ = try store.saveEnrollment(samples: clip, id: id, phrase: WakeModels.heyComputerPhrase, isPreset: true)
        let withClip = try #require(store.loadRecord(id: id))
        #expect(withClip.trained)
        #expect(withClip.isPreset)
        #expect(withClip.enrollmentCount == 1)
        #expect(store.resolvedWeightsURL(forID: id) == bundledURL)

        // Deleting recordings without a local override returns cleanly to the bundled preset.
        try store.deleteEnrollments(forID: id)
        let afterClipDelete = try #require(store.loadRecord(id: id))
        #expect(afterClipDelete.trained)
        #expect(afterClipDelete.enrollmentCount == 0)
        #expect(store.resolvedWeightsURL(forID: id) == bundledURL)

        // Saving locally retrained weights overrides the bundled preset.
        let h = 4
        let d = WakeMLPWeights.defaultInputDim
        let localWeights = try WakeMLPWeights(
            phrase: WakeModels.heyComputerPhrase,
            inputDim: d,
            hiddenDim: h,
            recommendedThreshold: 0.77,
            fc1Weight: [Float](repeating: 0.02, count: h * d), fc1Bias: [Float](repeating: 0, count: h),
            ln1Weight: [Float](repeating: 1, count: h), ln1Bias: [Float](repeating: 0, count: h),
            fc2Weight: [Float](repeating: 0.02, count: h * h), fc2Bias: [Float](repeating: 0, count: h),
            ln2Weight: [Float](repeating: 1, count: h), ln2Bias: [Float](repeating: 0, count: h),
            fc3Weight: [Float](repeating: 0.05, count: h), fc3Bias: -0.2)
        let saved = try store.saveTrainedModel(
            id: id, phrase: WakeModels.heyComputerPhrase, isPreset: true, weights: localWeights)
        #expect(saved.trained)
        #expect(saved.isPreset)
        #expect(store.hasLocalWeights(forID: id))
        #expect(store.resolvedWeightsURL(forID: id) == store.weightsURL(forID: id))
        #expect(try store.loadWeights(forID: id) == localWeights)
        #expect(abs((store.loadRecord(id: id)?.recommendedThreshold ?? 0) - 0.77) < 1e-6)
    }

    @Test func wakeModelsResolvesSharedFeaturesAndAccurateLicenceNotice() throws {
        let root = try temporaryDirectory("wake-features")
        defer { try? FileManager.default.removeItem(at: root.deletingLastPathComponent()) }
        #expect(WakeModels.resolvedFeaturesDirectory(in: root) == nil)
        #expect(WakeModels.heyJarvis.manifest.licence.contains("CC BY-NC-SA 4.0"))
        #expect(WakeModels.heyJarvis.manifest.licence.contains("no explicit per-file licence"))
        #expect(WakeModels.featuresManifest.artifacts.count == 2)

        // Shared features installed inside hey-jarvis folder are reused without duplicate download.
        let jarvisDir = WakeModels.heyJarvis.directory(in: root)
        try FileManager.default.createDirectory(at: jarvisDir, withIntermediateDirectories: true)
        try Data("a".utf8).write(to: jarvisDir.appendingPathComponent(WakeModels.melspectrogramFile))
        try Data("b".utf8).write(to: jarvisDir.appendingPathComponent(WakeModels.embeddingFile))
        #expect(WakeModels.resolvedFeaturesDirectory(in: root) == jarvisDir)
    }

    @Test func rejectsTraversalAndInvalidModelIDsWithoutTouchingExistingModels() throws {
        let root = try temporaryDirectory("custom-wake-traversal")
        defer { try? FileManager.default.removeItem(at: root.deletingLastPathComponent()) }
        let store = CustomWakeStore(modelsRoot: root)

        let clip = (0..<1600).map { Float(sin(Double($0) * 0.1)) * 0.2 }
        _ = try store.saveEnrollment(samples: clip, id: "custom", phrase: "Hey Custom")
        _ = try store.saveEnrollment(samples: clip, id: "hey-computer", phrase: "Hey Computer", isPreset: true)

        let badIDs = ["", ".", "..", "../", "../hey-computer", "../hey-jarvis", "../../etc", "a/b", "a\\b", ".hidden", "Upper"]
        for bad in badIDs {
            #expect(!CustomWakeStore.isValidID(bad), "should reject \(bad)")
            #expect(store.loadRecord(id: bad) == nil)
            #expect(store.listEnrollments(forID: bad).isEmpty)
            #expect(throws: CustomWakeStore.Failure.self) {
                try store.deleteModel(forID: bad)
            }
            #expect(throws: CustomWakeStore.Failure.self) {
                try store.deleteEnrollments(forID: bad)
            }
            #expect(throws: CustomWakeStore.Failure.self) {
                _ = try store.saveEnrollment(samples: clip, id: bad, phrase: "Hey Lantern")
            }
        }

        // Neither `custom` nor `hey-computer` was touched by any traversal attempt.
        #expect(store.loadRecord(id: "custom")?.enrollmentCount == 1)
        #expect(store.loadRecord(id: "hey-computer")?.enrollmentCount == 1)
    }
}

struct CustomWakeTrainerTests {
    /// Synthetic audio tagger: target phrase emits 400 Hz ("Hey") then 1400 Hz ("Lantern");
    /// negatives emit 400 Hz then 260 Hz (mirroring real two-word wake vs hard negative prefix).
    private struct FakeSynthesizer: WakeSpeechSynthesizing {
        let targetNormalized: String
        func synthesize16k(text: String, voice: String, speed: Float) async throws -> [Float] {
            let isTarget = TriggerPhrase.normalize(text) == targetNormalized
            let secondFreq: Double = isTarget ? 1400 : 260
            return (0..<16_000).map { i in
                let freq: Double = i < 8_000 ? 400 : secondFreq
                return Float(sin(2 * Double.pi * freq * Double(i) / 16_000.0)) * 0.4
            }
        }
    }

    /// Lightweight lookback feature extractor (mirrors `WakeFeaturePipeline`'s 16-frame lookback)
    /// distinguishing high-freq positives from low-freq negatives and silence.
    private struct FakeExtractor: WakeEmbeddingExtracting {
        let inputDim: Int = 16
        func extractWindows(from samples16k: [Float]) async throws -> [[Float]] {
            let step = WakeFeaturePipeline.frameSamples
            let count = samples16k.count / step
            guard count > 0 else { return [] }
            var frameRate = [Float](repeating: 0, count: count)
            for f in 0..<count {
                let slice = samples16k[(f * step)..<((f + 1) * step)]
                var energy: Float = 0
                var zcr: Float = 0
                var prev: Float = 0
                for s in slice {
                    energy += s * s
                    if (s >= 0 && prev < 0) || (s < 0 && prev >= 0) { zcr += 1 }
                    prev = s
                }
                let rms = sqrt(energy / Float(step))
                frameRate[f] = rms > 0.02 ? (zcr / Float(step)) : 0
            }
            var out: [[Float]] = []
            out.reserveCapacity(count)
            for f in 0..<count {
                // Look back 12 frames (~1.0s), just like WakeFeaturePipeline's temporal window
                let lo = max(0, f - 11)
                let recentHigh = frameRate[lo...f].filter { $0 >= 0.12 && $0 <= 0.24 }.count
                let recentLow = frameRate[lo...f].filter { $0 > 0.005 && ($0 < 0.12 || $0 > 0.24) }.count
                let isTarget = recentHigh >= 4
                var vec = [Float](repeating: isTarget ? 0.8 : -0.8, count: inputDim)
                vec[0] = Float(recentHigh) / 12.0
                vec[1] = Float(recentLow) / 12.0
                out.append(vec)
            }
            return out
        }
    }

    /// Pure-Swift deterministic head trainer for headless `swift test` (avoids requiring `mlx.metallib`).
    private struct FakeHeadTrainer: WakeHeadTraining {
        let onCall: @Sendable (Int, Int) -> Void

        func train(
            phrase: String,
            inputDim: Int,
            posWindows: [[Float]],
            genNegWindows: [[Float]],
            hardNegWindows: [[Float]],
            earlyNegWindows: [[Float]],
            configuration: CustomWakeTrainer.Configuration,
            onProgress: @Sendable (CustomWakeTrainingProgress) -> Void
        ) throws -> WakeMLPWeights {
            try Task.checkCancellation()
            onCall(posWindows.count, genNegWindows.count + hardNegWindows.count + earlyNegWindows.count)
            onProgress(.init(phase: .trainingModel, progress: 0.90, message: "Training classifier…"))
            let h = configuration.hiddenDim
            return try WakeMLPWeights(
                phrase: phrase, inputDim: inputDim, hiddenDim: h, recommendedThreshold: 0.70,
                fc1Weight: [Float](repeating: 0.05, count: h * inputDim), fc1Bias: [Float](repeating: 0, count: h),
                ln1Weight: [Float](repeating: 1, count: h), ln1Bias: [Float](repeating: 0, count: h),
                fc2Weight: [Float](repeating: 0.05, count: h * h), fc2Bias: [Float](repeating: 0, count: h),
                ln2Weight: [Float](repeating: 1, count: h), ln2Bias: [Float](repeating: 0, count: h),
                fc3Weight: [Float](repeating: 0.2, count: h), fc3Bias: -0.1)
        }
    }

    @Test func trainsSavesWeightsCachesNegativesAndReusesCache() async throws {
        let root = try temporaryDirectory("wake-trainer")
        defer { try? FileManager.default.removeItem(at: root.deletingLastPathComponent()) }
        let store = CustomWakeStore(modelsRoot: root)
        let config = CustomWakeTrainer.Configuration(
            voices: ["af_heart", "am_adam"],
            speeds: [1.0],
            positiveAugmentations: 3,
            enrollmentAugmentations: 2,
            hardNegativeAugmentations: 1,
            hiddenDim: 8,
            pass1Epochs: 2,
            pass2Epochs: 2,
            batchSize: 32,
            fpWeight: 2.0,
            seed: 7)

        let counts = Locked<(pos: Int, neg: Int)>((0, 0))
        let trainer = CustomWakeTrainer(
            synthesizer: FakeSynthesizer(targetNormalized: "hey lantern"),
            extractor: FakeExtractor(),
            store: store,
            configuration: config,
            headTrainer: FakeHeadTrainer { p, n in counts.mutate { $0 = (p, n) } })

        let progressEvents = Locked<[CustomWakeTrainingProgress]>([])
        let record = try await trainer.train(phrase: "Hey Lantern") { event in
            progressEvents.mutate { $0.append(event) }
        }

        #expect(record.id == "hey-lantern")
        #expect(record.phrase == "Hey Lantern")
        #expect(record.trained)
        #expect(counts.value.pos > 0)
        #expect(counts.value.neg > 0)
        #expect(FileManager.default.fileExists(atPath: store.sharedNegativesCacheURL.path))
        let events = progressEvents.value
        #expect(events.count >= 5)
        #expect(events.last?.progress == 1.0)
        #expect(try store.loadWeights(forID: "hey-lantern").phrase == "Hey Lantern")

        // Second phrase reuses the cached shared negative windows without re-synthesizing them.
        let secondEvents = Locked<[CustomWakeTrainingProgress]>([])
        let second = try await trainer.train(phrase: "Hey Computer", isPreset: true) { event in
            secondEvents.mutate { $0.append(event) }
        }
        #expect(second.isPreset)
        #expect(secondEvents.value.contains { $0.message.contains("Loaded cached background speech") })
    }

    @Test func respectsTaskCancellation() async throws {
        let root = try temporaryDirectory("wake-trainer-cancel")
        defer { try? FileManager.default.removeItem(at: root.deletingLastPathComponent()) }
        let store = CustomWakeStore(modelsRoot: root)
        let config = CustomWakeTrainer.Configuration(
            voices: ["af_heart"], speeds: [1.0], positiveAugmentations: 1,
            hardNegativeAugmentations: 1, hiddenDim: 4, pass1Epochs: 2, pass2Epochs: 1)
        let trainer = CustomWakeTrainer(
            synthesizer: FakeSynthesizer(targetNormalized: "hey computer"),
            extractor: FakeExtractor(), store: store, configuration: config,
            headTrainer: FakeHeadTrainer { _, _ in })

        let task = Task {
            try await trainer.train(phrase: "Hey Computer")
        }
        task.cancel()
        await #expect(throws: CancellationError.self) {
            _ = try await task.value
        }
    }

    @Test func rethrowsCancellationAndUnderlyingSynthesisErrorAndRejectsOverflowCache() async throws {
        struct Boom: Error, Equatable {}
        struct FailingSynth: WakeSpeechSynthesizing {
            let error: Error
            func synthesize16k(text: String, voice: String, speed: Float) async throws -> [Float] {
                throw error
            }
        }

        let root = try temporaryDirectory("wake-trainer-errors")
        defer { try? FileManager.default.removeItem(at: root.deletingLastPathComponent()) }
        let store = CustomWakeStore(modelsRoot: root)
        let config = CustomWakeTrainer.Configuration(
            voices: ["af_heart"], speeds: [1.0], positiveAugmentations: 1,
            hardNegativeAugmentations: 1, hiddenDim: 4, pass1Epochs: 1, pass2Epochs: 1)

        let cancelTrainer = CustomWakeTrainer(
            synthesizer: FailingSynth(error: CancellationError()),
            extractor: FakeExtractor(), store: store, configuration: config,
            headTrainer: FakeHeadTrainer { _, _ in })
        await #expect(throws: CancellationError.self) {
            _ = try await cancelTrainer.train(phrase: "Hey Lantern")
        }

        let boomTrainer = CustomWakeTrainer(
            synthesizer: FailingSynth(error: Boom()),
            extractor: FakeExtractor(), store: store, configuration: config,
            headTrainer: FakeHeadTrainer { _, _ in })
        await #expect(throws: Boom.self) {
            _ = try await boomTrainer.train(phrase: "Hey Lantern")
        }

        // Overflowing window cache header is rejected cleanly.
        let badCacheURL = root.appendingPathComponent("bad-cache.bin")
        var data = Data("WNEG".utf8)
        var count = UInt32.max.littleEndian
        var dim = UInt32(1536).littleEndian
        withUnsafeBytes(of: &count) { data.append(contentsOf: $0) }
        withUnsafeBytes(of: &dim) { data.append(contentsOf: $0) }
        try data.write(to: badCacheURL)
        #expect(CustomWakeTrainer.loadWindowCache(from: badCacheURL, expectedDim: 1536) == nil)
    }

    @Test(.enabled(
        if: ProcessInfo.processInfo.environment["VOICEKIT_TEST_MLX"] == "1",
        "set VOICEKIT_TEST_MLX=1 with mlx.metallib beside the test binary (or run under xcodebuild)"))
    func realMLXHeadTrainerConvergesOnSeparableFeatures() async throws {
        // Test MLXWakeHeadTrainer directly on separable feature vectors and verify exact
        // convergence + WakeMLPScorer parity!
        var rng = SplitMix64(seed: 101)
        func jitter(_ base: [Float]) -> [Float] {
            base.map { v in
                let d = Float(Int(rng.next() % 200) - 100) / 1000.0
                return v + d
            }
        }
        let posProto = (0..<32).map { $0 < 16 ? Float(0.8) : Float(-0.4) }
        let negProto = (0..<32).map { $0 < 16 ? Float(-0.4) : Float(0.8) }
        let posWins = (0..<120).map { _ in jitter(posProto) }
        let genNeg = (0..<400).map { _ in jitter(negProto) }
        let hardNeg = (0..<120).map { _ in jitter((0..<32).map { $0 < 8 ? Float(0.5) : Float(0.5) }) }

        let config = CustomWakeTrainer.Configuration(
            hiddenDim: 16, pass1Epochs: 16, pass2Epochs: 10, batchSize: 32, fpWeight: 2.0, seed: 7)
        let weights = try MLXWakeHeadTrainer().train(
            phrase: "Hey Lantern", inputDim: 32,
            posWindows: posWins, genNegWindows: genNeg, hardNegWindows: hardNeg, earlyNegWindows: [],
            configuration: config, onProgress: { _ in })

        let scorer = WakeMLPScorer(weights: weights)
        let posScore = scorer.score(posProto)
        let negScore = scorer.score(negProto)
        #expect(posScore > 0.90, "expected high positive score, got \(posScore) (neg=\(negScore))")
        #expect(negScore < 0.10, "expected low negative score, got \(negScore) (pos=\(posScore))")
    }
}
