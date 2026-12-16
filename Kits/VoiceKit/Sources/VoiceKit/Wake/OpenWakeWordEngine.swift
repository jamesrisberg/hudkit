import Foundation
import OnnxRuntimeBindings

/// openWakeWord's streaming pipeline, in process: shared `WakeFeaturePipeline` (melspectrogram
/// + speech-embedding ONNX models), then an ONNX keyword classifier over the last 16 embeddings.
/// A faithful port of openwakeword 0.6.0 `AudioFeatures._streaming_features` for 1280-sample
/// steps (checked against the Python scores in the tests).
public actor OpenWakeWordEngine: WakeScoringEngine {
    public enum Failure: LocalizedError {
        case missingModel(String), badOutput(String)
        public var errorDescription: String? {
            switch self {
            case .missingModel(let name): return "The wake model file \(name) is missing. Download it again."
            case .badOutput(let name): return "The wake model \(name) returned an unexpected result."
            }
        }
    }

    public static let frameSamples = WakeFeaturePipeline.frameSamples
    private static let embeddingSize = WakeFeaturePipeline.embeddingSize

    private let pipeline: WakeFeaturePipeline
    private let classifier: WakeFeaturePipeline.Model
    private let featureFrames: Int

    /// Loads the three models of an installed `WakeModel` folder.
    public init(model: WakeModel, directory: URL) throws {
        try self.init(directory: directory, classifier: model.classifier)
    }

    public init(directory: URL, classifier classifierFile: String, featureFrames: Int = 16) throws {
        let pipeline: WakeFeaturePipeline
        do {
            pipeline = try WakeFeaturePipeline(directory: directory, featureFrames: featureFrames)
        } catch let error as WakeFeaturePipeline.Failure {
            throw Self.map(error)
        }
        let options = try ORTSessionOptions()
        try options.setIntraOpNumThreads(1)
        let classifier: WakeFeaturePipeline.Model
        do {
            classifier = try WakeFeaturePipeline.loadModel(
                classifierFile, in: directory, env: pipeline.env, options: options)
        } catch let error as WakeFeaturePipeline.Failure {
            throw Self.map(error)
        }
        self.pipeline = pipeline
        self.classifier = classifier
        self.featureFrames = featureFrames
    }

    public func reset() async throws {
        do {
            try pipeline.reset()
        } catch let error as WakeFeaturePipeline.Failure {
            throw Self.map(error)
        }
    }

    public func score(_ frame: [Float]) async throws -> Float {
        let step: (window: [Float], ready: Bool)?
        do {
            step = try pipeline.push(frame)
        } catch let error as WakeFeaturePipeline.Failure {
            throw Self.map(error)
        }
        guard let step else { return 0 }
        let output: [Float]
        do {
            output = try WakeFeaturePipeline.run(
                classifier, step.window, shape: [1, featureFrames, Self.embeddingSize])
        } catch let error as WakeFeaturePipeline.Failure {
            throw Self.map(error)
        }
        guard let value = output.first, value.isFinite else { throw Failure.badOutput("classifier") }
        // Upstream reports zero for the first five frames after a reset.
        return step.ready ? min(1, max(0, value)) : 0
    }

    private static func map(_ error: WakeFeaturePipeline.Failure) -> Failure {
        switch error {
        case .missingModel(let name): return .missingModel(name)
        case .badOutput(let name): return .badOutput(name)
        }
    }
}
