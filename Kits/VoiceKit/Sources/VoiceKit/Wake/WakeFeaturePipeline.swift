import Foundation
import OnnxRuntimeBindings

/// Shared openWakeWord 0.6.0 streaming audio-feature pipeline: melspectrogram ONNX model
/// followed by Google's speech-embedding ONNX model, producing 96-dimensional embeddings at
/// 80 ms steps (1280 samples @ 16 kHz) and sliding `featureFrames × 96` windows.
///
/// Reused by `OpenWakeWordEngine` (ONNX classifiers), `NativeWakeEngine` (Accelerate MLP
/// classifiers), and `CustomWakeTrainer` (offline feature extraction during on-Mac training).
/// Not thread-safe on its own; callers serialize access inside an actor.
public final class WakeFeaturePipeline {
    public enum Failure: LocalizedError {
        case missingModel(String), badOutput(String)
        public var errorDescription: String? {
            switch self {
            case .missingModel(let name): return "The wake model file \(name) is missing. Download it again."
            case .badOutput(let name): return "The wake model \(name) returned an unexpected result."
            }
        }
    }

    struct Model {
        let session: ORTSession
        let input: String
        let output: String
    }

    public static let frameSamples = 1280
    public static let melBins = 32
    public static let embeddingWindow = 76
    public static let embeddingSize = 96
    public static let defaultFeatureFrames = 16
    /// Samples of context before each step (three 10 ms hops), as upstream.
    private static let melContext = 160 * 3

    let env: ORTEnv
    private let mel: Model
    private let embedding: Model
    public let featureFrames: Int

    private var raw: [Float] = []
    private var mels: [[Float]] = []
    private var features: [[Float]] = []
    private var initialFeatures: [[Float]]?
    private var steps = 0

    /// Loads `melspectrogram.onnx` and `embedding_model.onnx` from `directory`.
    public init(directory: URL, featureFrames: Int = defaultFeatureFrames) throws {
        let env = try ORTEnv(loggingLevel: .warning)
        let options = try ORTSessionOptions()
        // One thread: a few milliseconds per 80 ms frame, and no burst of cores while idle-listening.
        try options.setIntraOpNumThreads(1)
        self.env = env
        self.mel = try Self.loadModel(WakeModels.melspectrogramFile, in: directory, env: env, options: options)
        self.embedding = try Self.loadModel(WakeModels.embeddingFile, in: directory, env: env, options: options)
        self.featureFrames = featureFrames
    }

    static func loadModel(_ name: String, in directory: URL, env: ORTEnv, options: ORTSessionOptions) throws -> Model {
        let path = directory.appendingPathComponent(name).path
        guard FileManager.default.fileExists(atPath: path) else { throw Failure.missingModel(name) }
        let session = try ORTSession(env: env, modelPath: path, sessionOptions: options)
        guard let input = try session.inputNames().first, let output = try session.outputNames().first
        else { throw Failure.badOutput(name) }
        return Model(session: session, input: input, output: output)
    }

    /// Clears temporal context and pre-fills the feature history with 4 s of deterministic low-level noise.
    public func reset() throws {
        raw = []
        mels = Array(repeating: Array(repeating: 1, count: Self.melBins), count: Self.embeddingWindow)
        if initialFeatures == nil {
            var generator = SplitMix64(seed: 0x4152_4348)
            let noise = (0..<64_000).map { _ in Float(Int(generator.next() % 2000) - 1000) }
            let spectrum = try melspectrogram(noise)
            let windows = stride(from: 0, to: spectrum.count, by: 8)
                .filter { $0 + Self.embeddingWindow <= spectrum.count }
                .map { Array(spectrum[$0..<($0 + Self.embeddingWindow)]) }
            initialFeatures = try embed(windows)
        }
        features = initialFeatures ?? []
        steps = 0
    }

    /// Consumes one 1280-sample frame (80 ms @ 16 kHz) and returns the flattened
    /// `featureFrames * embeddingSize` (1536) window plus whether this step is past the
    /// 5-frame upstream warm-up mask (`ready`).
    public func push(_ frame: [Float]) throws -> (window: [Float], ready: Bool)? {
        guard frame.count == Self.frameSamples, frame.allSatisfy(\.isFinite) else {
            throw WakeDetectorError.invalidAudio
        }
        if mels.isEmpty { try reset() }
        // Same scaling as openWakeWord's PCM16 input: clipped, to PCM16 by truncation, then back to float.
        raw.append(contentsOf: frame.map { Float(Int16(max(-1, min(1, $0)) * 32767)) })
        if raw.count > Self.frameSamples + Self.melContext {
            raw.removeFirst(raw.count - (Self.frameSamples + Self.melContext))
        }
        mels.append(contentsOf: try melspectrogram(raw))
        if mels.count > 970 { mels.removeFirst(mels.count - 970) }
        features.append(contentsOf: try embed([Array(mels.suffix(Self.embeddingWindow))]))
        if features.count > 120 { features.removeFirst(features.count - 120) }
        let window = Array(features.suffix(featureFrames))
        guard window.count == featureFrames else { return nil }
        let ready = steps >= 5
        steps += 1
        var flat: [Float] = []
        flat.reserveCapacity(featureFrames * Self.embeddingSize)
        for row in window { flat.append(contentsOf: row) }
        return (flat, ready)
    }

    /// Extracts all flattened `featureFrames * embeddingSize` windows for a full 16 kHz mono clip,
    /// bit-identical to streaming `push(_:)` frame by frame (resetting context first).
    public func extractWindows(from samples: [Float]) throws -> [[Float]] {
        try reset()
        let frameCount = samples.count / Self.frameSamples
        guard frameCount > 0 else { return [] }
        var windows: [[Float]] = []
        windows.reserveCapacity(frameCount)
        var start = 0
        while start + Self.frameSamples <= samples.count {
            let frame = Array(samples[start..<(start + Self.frameSamples)])
            if let step = try push(frame) {
                windows.append(step.window)
            }
            start += Self.frameSamples
        }
        return windows
    }

    private func melspectrogram(_ samples: [Float]) throws -> [[Float]] {
        let output = try Self.run(mel, samples, shape: [1, samples.count])
        guard output.count % Self.melBins == 0 else { throw Failure.badOutput("melspectrogram") }
        return stride(from: 0, to: output.count, by: Self.melBins).map { start in
            output[start..<(start + Self.melBins)].map { $0 / 10 + 2 }
        }
    }

    private func embed(_ windows: [[[Float]]]) throws -> [[Float]] {
        guard !windows.isEmpty else { return [] }
        let flat = windows.flatMap { $0.flatMap { $0 } }
        let output = try Self.run(
            embedding, flat, shape: [windows.count, Self.embeddingWindow, Self.melBins, 1])
        guard output.count == windows.count * Self.embeddingSize else {
            throw Failure.badOutput("embedding")
        }
        return stride(from: 0, to: output.count, by: Self.embeddingSize).map {
            Array(output[$0..<($0 + Self.embeddingSize)])
        }
    }

    /// ONNX Runtime's Objective-C API hands back autoreleased tensors and data. The pool frees them
    /// as each call returns: frames scored back to back (an evaluation or training run) would
    /// otherwise retain every tensor until the thread next idles.
    static func run(_ model: Model, _ values: [Float], shape: [Int]) throws -> [Float] {
        try autoreleasepool {
            let data = values.withUnsafeBufferPointer { NSMutableData(bytes: $0.baseAddress, length: $0.count * 4) }
            let tensor = try ORTValue(
                tensorData: data, elementType: .float, shape: shape.map { NSNumber(value: $0) })
            let outputs = try model.session.run(
                withInputs: [model.input: tensor], outputNames: [model.output], runOptions: nil)
            guard let result = outputs[model.output] else { throw Failure.badOutput(model.output) }
            let bytes = try result.tensorData() as Data
            return bytes.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
        }
    }
}

/// Deterministic noise for the feature pre-fill, so detection is reproducible.
struct SplitMix64: RandomNumberGenerator {
    private var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
