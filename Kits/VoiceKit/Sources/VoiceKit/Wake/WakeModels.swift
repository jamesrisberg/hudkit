import Foundation

/// A wake phrase and the pinned openWakeWord files that detect it: the two shared feature
/// models plus the phrase's classifier, installed together in one folder.
public struct WakeModel: Sendable, Identifiable {
    public var id: String { manifest.id }
    public let phrase: String
    /// The classifier's file name inside the installed folder.
    public let classifier: String
    public let manifest: ModelManifest

    public init(phrase: String, classifier: String, manifest: ModelManifest) {
        self.phrase = phrase
        self.classifier = classifier
        self.manifest = manifest
    }

    /// The install folder under a host's models root (`<root>/<manifest id>`).
    public func directory(in root: URL) -> URL {
        root.appendingPathComponent(manifest.id, isDirectory: true)
    }
}

/// The wake models VoiceKit knows. openWakeWord ONNX files are downloaded on demand into a folder
/// the host chooses; the pure Apache-2.0 `"Hey Computer"` classifier head is bundled as a VoiceKit
/// resource and uses the shared openWakeWord feature models at runtime.
public enum WakeModels {
    public static let melspectrogramFile = "melspectrogram.onnx"
    public static let embeddingFile = "embedding_model.onnx"

    /// The built-in Apache-2.0 preset bundled in VoiceKit (and retrainable on this Mac via Kokoro + MLX).
    public static let heyComputerID = "hey-computer"
    public static let heyComputerPhrase = "Hey Computer"

    /// Shared openWakeWord feature models (melspectrogram and speech embedding).
    /// Upstream speech embedding provenance is Google TFHub `speech_embedding` (Apache-2.0) and
    /// openWakeWord code is Apache-2.0; the exported v0.5.1 release ONNX files themselves carry no
    /// explicit per-file licence statement.
    static let featureArtifacts: [ModelArtifact] = [
        .init(
            path: melspectrogramFile, size: 1_087_958,
            sha256: "ba2b0e0f8b7b875369a2c89cb13360ff53bac436f2895cced9f479fa65eb176f"),
        .init(
            path: embeddingFile, size: 1_326_578,
            sha256: "70d164290c1d095d1d4ee149bc5e00543250a7316b59f31d056cff7bd3075c1f"),
    ]

    /// Manifest for the shared feature models alone (needed by custom wake words and the
    /// "Hey Computer" preset, without downloading any CC BY-NC-SA pre-trained classifier).
    public static let featuresManifest = ModelManifest(
        id: "openwakeword-features-v0.5.1",
        displayName: "wake feature models",
        baseURL: URL(string: "https://github.com/dscripka/openWakeWord/releases/download/v0.5.1/")!,
        artifacts: featureArtifacts,
        licence:
            "Shared feature ONNX files from openWakeWord v0.5.1 (code: Apache-2.0; upstream Google TFHub speech_embedding: Apache-2.0; no explicit per-file licence on the release ONNX files).",
        redistributable: false)

    /// The install folder for the shared feature models under a host's models root.
    public static func featuresDirectory(in root: URL) -> URL {
        root.appendingPathComponent(featuresManifest.id, isDirectory: true)
    }

    /// Resolves a folder containing both shared feature ONNX files (`melspectrogram.onnx` and
    /// `embedding_model.onnx`), checking the dedicated features folder first and then any
    /// installed built-in wake model folder (such as Hey Jarvis) to avoid duplicate downloads.
    public static func resolvedFeaturesDirectory(in root: URL) -> URL? {
        let candidates = [featuresDirectory(in: root)] + all.map { $0.directory(in: root) }
        let fm = FileManager.default
        return candidates.first { dir in
            fm.fileExists(atPath: dir.appendingPathComponent(melspectrogramFile).path)
                && fm.fileExists(atPath: dir.appendingPathComponent(embeddingFile).path)
        }
    }

    /// openWakeWord's "hey jarvis" classifier. CC BY-NC-SA 4.0: personal, non-commercial use
    /// only, so it is never bundled with an app or a release; the person downloads it.
    public static let heyJarvis = WakeModel(
        phrase: "Hey Jarvis",
        classifier: "hey_jarvis_v0.1.onnx",
        manifest: ModelManifest(
            id: "openwakeword-hey-jarvis-v0.1",
            displayName: "wake model",
            baseURL: URL(string: "https://github.com/dscripka/openWakeWord/releases/download/v0.5.1/")!,
            artifacts: featureArtifacts + [
                .init(
                    path: "hey_jarvis_v0.1.onnx", size: 1_271_370,
                    sha256: "94a13cfe60075b132f6a472e7e462e8123ee70861bc3fb58434a73712ee0d2cb"),
            ],
            licence:
                "openWakeWord “hey jarvis” classifier: CC BY-NC-SA 4.0 (personal, non-commercial use). Shared feature ONNX files: upstream Google TFHub speech_embedding & openWakeWord code Apache-2.0 (no explicit per-file licence on release ONNX files).",
            redistributable: false))

    public static let all: [WakeModel] = [heyJarvis]

    /// The model for a phrase, compared as `TriggerPhrase.normalize` does; nil when no built-in
    /// ONNX model detects that phrase.
    public static func model(forPhrase phrase: String) -> WakeModel? {
        let key = TriggerPhrase.normalize(phrase)
        return all.first { TriggerPhrase.normalize($0.phrase) == key }
    }
}
