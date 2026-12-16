import AVFoundation
import Foundation

/// Persisted metadata for one locally trained wake word (either the permitted-licence
/// `"Hey Computer"` preset or a user-created custom phrase).
public struct CustomWakeRecord: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public let phrase: String
    public let isPreset: Bool
    public let recommendedThreshold: Double
    public let createdAt: Date
    public let updatedAt: Date
    public let trained: Bool
    public let enrollmentCount: Int

    public init(
        id: String, phrase: String, isPreset: Bool = false, recommendedThreshold: Double = 0.70,
        createdAt: Date = Date(), updatedAt: Date = Date(), trained: Bool = false, enrollmentCount: Int = 0
    ) {
        self.id = id
        self.phrase = phrase
        self.isPreset = isPreset
        self.recommendedThreshold = recommendedThreshold
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.trained = trained
        self.enrollmentCount = enrollmentCount
    }
}

/// Manages locally trained custom wake models, the permitted-licence `"Hey Computer"` preset,
/// and optional user enrolment WAV recordings under `<modelsRoot>/custom-wake/`.
///
/// Privacy invariant: enrolment recordings are stored *only* inside `<modelsRoot>/custom-wake/<id>/enrollments/`
/// when the user explicitly records enrolment clips, are used *only* for training/retraining that
/// phrase, and can be deleted independently of the trained weights (`deleteEnrollments(id:)`).
/// All other wake audio preserves `wake-word-guard.md`'s never-stored rule.
public struct CustomWakeStore: Sendable {
    public enum Failure: LocalizedError, Equatable {
        case invalidID(String)
        case unsafePath(String)

        public var errorDescription: String? {
            switch self {
            case .invalidID(let id):
                return "Invalid wake model id “\(id)”. Use lowercase letters, digits, hyphens, or underscores."
            case .unsafePath(let path):
                return "Refused operation outside custom wake storage (\(path))."
            }
        }
    }

    public static let folderName = "custom-wake"
    public static let metadataFilename = "metadata.json"
    public static let weightsFilename = "weights.bin"
    public static let enrollmentsFolderName = "enrollments"
    public static let sharedNegativesFilename = ".shared-negatives-v1.bin"
    public static let resourceBundleName = "VoiceKit_VoiceKit.bundle"
    public static let bundledPresetIDs: [String] = [WakeModels.heyComputerID]
    public static let maximumIDLength = 64

    public let root: URL
    public let customRoot: URL

    public init(modelsRoot: URL) {
        self.root = modelsRoot
        self.customRoot = modelsRoot.appendingPathComponent(Self.folderName, isDirectory: true)
    }

    /// Strict identifier check: `^[a-z0-9][a-z0-9_-]*$` (1...64 chars), rejecting `.`, `/`, `\`,
    /// `..`, whitespace, or uppercase traversal tricks.
    public static func isValidID(_ id: String) -> Bool {
        guard !id.isEmpty, id.count <= maximumIDLength else { return false }
        let scalars = Array(id.unicodeScalars)
        guard let first = scalars.first, Self.isLowerAlphaNum(first) else { return false }
        return scalars.allSatisfy { Self.isLowerAlphaNum($0) || $0 == "-" || $0 == "_" }
    }

    /// Validates an explicit model identifier without silently rewriting traversal characters.
    public static func validatedID(_ id: String) throws -> String {
        guard isValidID(id) else { throw Failure.invalidID(id) }
        return id
    }

    /// Canonical filesystem-safe id for a phrase: `"Hey Lantern"` → `"hey-lantern"`.
    public static func id(forPhrase phrase: String) -> String {
        let normalized = TriggerPhrase.normalize(phrase)
        let slug = normalized.replacingOccurrences(of: " ", with: "-")
            .trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        let clipped = String(slug.prefix(maximumIDLength))
        return isValidID(clipped) ? clipped : "custom"
    }

    public func modelDirectory(forID id: String) -> URL {
        customRoot.appendingPathComponent(id, isDirectory: true)
    }

    public func metadataURL(forID id: String) -> URL {
        modelDirectory(forID: id).appendingPathComponent(Self.metadataFilename)
    }

    public func weightsURL(forID id: String) -> URL {
        modelDirectory(forID: id).appendingPathComponent(Self.weightsFilename)
    }

    public func enrollmentsDirectory(forID id: String) -> URL {
        modelDirectory(forID: id).appendingPathComponent(Self.enrollmentsFolderName, isDirectory: true)
    }

    public var sharedNegativesCacheURL: URL {
        customRoot.appendingPathComponent(Self.sharedNegativesFilename)
    }

    /// Directory containing a bundled preset's `weights.bin` (and `metadata.json`), or `nil`
    /// when `id` has no bundled preset. Uses a non-trapping lookup across `VoiceKit_VoiceKit.bundle`
    /// and the source checkout so callers never crash if the bundle is absent.
    public static func bundledPresetDirectory(forID id: String) -> URL? {
        guard isValidID(id) else { return nil }
        let fm = FileManager.default
        for root in bundledResourceDirectories() {
            let dir = root.appendingPathComponent(id, isDirectory: true)
            if fm.fileExists(atPath: dir.appendingPathComponent(weightsFilename).path) {
                return dir
            }
        }
        return nil
    }

    /// Bundled `weights.bin` for `id`, if VoiceKit ships a preset for it.
    public static func bundledPresetWeightsURL(forID id: String) -> URL? {
        bundledPresetDirectory(forID: id)?.appendingPathComponent(weightsFilename)
    }

    /// Bundled `metadata.json` for `id`, if VoiceKit ships a preset for it.
    public static func bundledPresetMetadataURL(forID id: String) -> URL? {
        guard let dir = bundledPresetDirectory(forID: id) else { return nil }
        let url = dir.appendingPathComponent(metadataFilename)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    /// True when the user has locally trained/retrained weights on disk under `customRoot`.
    public func hasLocalWeights(forID id: String) -> Bool {
        Self.isValidID(id) && FileManager.default.fileExists(atPath: weightsURL(forID: id).path)
    }

    /// True when VoiceKit ships bundled preset weights for `id`.
    public func hasBundledPreset(forID id: String) -> Bool {
        Self.bundledPresetWeightsURL(forID: id) != nil
    }

    /// Effective weights URL for `id`: locally trained weights take precedence over any bundled preset.
    public func resolvedWeightsURL(forID id: String) -> URL? {
        guard Self.isValidID(id) else { return nil }
        let local = weightsURL(forID: id)
        if FileManager.default.fileExists(atPath: local.path) {
            return local
        }
        return Self.bundledPresetWeightsURL(forID: id)
    }

    /// Lists all records in `customRoot` merged with any bundled presets (local records take
    /// precedence by id), sorted with presets first and then alphabetically by phrase.
    public func listRecords() -> [CustomWakeRecord] {
        let fm = FileManager.default
        var byID: [String: CustomWakeRecord] = [:]
        if let entries = try? fm.contentsOfDirectory(
            at: customRoot, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]
        ) {
            for url in entries {
                guard (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else { continue }
                let candidateID = url.lastPathComponent
                guard Self.isValidID(candidateID), let record = loadRecord(id: candidateID) else { continue }
                byID[record.id] = record
            }
        }
        for presetID in Self.bundledPresetIDs where byID[presetID] == nil {
            if let bundled = loadRecord(id: presetID) {
                byID[bundled.id] = bundled
            }
        }
        return byID.values.sorted { lhs, rhs in
            if lhs.isPreset != rhs.isPreset { return lhs.isPreset }
            return lhs.phrase.localizedCaseInsensitiveCompare(rhs.phrase) == .orderedAscending
        }
    }

    /// Loads one record (checking local storage first, then any bundled preset), refreshing live
    /// `trained` (local or bundled weights exist) and `enrollmentCount`.
    public func loadRecord(id: String) -> CustomWakeRecord? {
        guard Self.isValidID(id) else { return nil }
        let decoded: CustomWakeRecord? = {
            if let data = try? Data(contentsOf: metadataURL(forID: id)),
               let local = try? JSONDecoder().decode(CustomWakeRecord.self, from: data)
            {
                return local
            }
            if let bundledMeta = Self.bundledPresetMetadataURL(forID: id),
               let data = try? Data(contentsOf: bundledMeta),
               let bundled = try? JSONDecoder().decode(CustomWakeRecord.self, from: data)
            {
                return bundled
            }
            return nil
        }()
        guard let decoded else { return nil }
        let hasWeights = resolvedWeightsURL(forID: id) != nil
        let count = listEnrollments(forID: id).count
        return CustomWakeRecord(
            id: decoded.id, phrase: decoded.phrase, isPreset: decoded.isPreset,
            recommendedThreshold: decoded.recommendedThreshold,
            createdAt: decoded.createdAt, updatedAt: decoded.updatedAt,
            trained: hasWeights, enrollmentCount: count)
    }

    /// Finds a trained record matching `phrase` (normalized).
    public func trainedRecord(forPhrase phrase: String) -> CustomWakeRecord? {
        let key = TriggerPhrase.normalize(phrase)
        return listRecords().first { $0.trained && TriggerPhrase.normalize($0.phrase) == key }
    }

    /// Loads the effective `WakeMLPWeights` for `id` (local override first, then bundled preset),
    /// or throws if missing/unreadable.
    public func loadWeights(forID id: String) throws -> WakeMLPWeights {
        let validID = try Self.validatedID(id)
        let url = resolvedWeightsURL(forID: validID) ?? weightsURL(forID: validID)
        return try WakeMLPWeights.load(from: url)
    }

    /// Saves metadata and trained weights atomically for `id`.
    @discardableResult
    public func saveTrainedModel(
        id: String, phrase: String, isPreset: Bool = false, weights: WakeMLPWeights
    ) throws -> CustomWakeRecord {
        let validID = try Self.validatedID(id)
        let dir = try containedModelDirectory(forID: validID)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try weights.write(to: weightsURL(forID: validID))
        let existing = loadRecord(id: validID)
        let now = Date()
        let record = CustomWakeRecord(
            id: validID, phrase: phrase.trimmingCharacters(in: .whitespacesAndNewlines),
            isPreset: isPreset || (existing?.isPreset ?? false),
            recommendedThreshold: weights.recommendedThreshold,
            createdAt: existing?.createdAt ?? now,
            updatedAt: now,
            trained: true,
            enrollmentCount: listEnrollments(forID: validID).count)
        try writeMetadata(record)
        return record
    }

    /// Ensures a local metadata record exists before/when enrolment clips are saved (even prior to training).
    @discardableResult
    public func ensureRecord(id: String, phrase: String, isPreset: Bool = false) throws -> CustomWakeRecord {
        let validID = try Self.validatedID(id)
        let dir = try containedModelDirectory(forID: validID)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        if FileManager.default.fileExists(atPath: metadataURL(forID: validID).path),
           let existing = loadRecord(id: validID)
        {
            return existing
        }
        let now = Date()
        let base = loadRecord(id: validID)
        let record = CustomWakeRecord(
            id: validID,
            phrase: base?.phrase ?? phrase.trimmingCharacters(in: .whitespacesAndNewlines),
            isPreset: isPreset || (base?.isPreset ?? false),
            recommendedThreshold: base?.recommendedThreshold ?? 0.70,
            createdAt: base?.createdAt ?? now,
            updatedAt: base?.updatedAt ?? now,
            trained: resolvedWeightsURL(forID: validID) != nil,
            enrollmentCount: listEnrollments(forID: validID).count)
        try writeMetadata(record)
        return record
    }

    // MARK: - Enrolment Recordings (local only, deletable)

    /// Saves a 16 kHz mono float32 enrolment clip as a 16-bit PCM WAV inside the model's
    /// `enrollments/` folder (`0700` folder, `0600` clip), creating the model record if needed.
    @discardableResult
    public func saveEnrollment(samples: [Float], id: String, phrase: String, isPreset: Bool = false) throws -> URL {
        guard !samples.isEmpty, samples.allSatisfy(\.isFinite) else {
            throw WakeDetectorError.invalidAudio
        }
        let validID = try Self.validatedID(id)
        _ = try ensureRecord(id: validID, phrase: phrase, isPreset: isPreset)
        let modelDir = try containedModelDirectory(forID: validID)
        let dir = modelDir.appendingPathComponent(Self.enrollmentsFolderName, isDirectory: true)
        try FileManager.default.createDirectory(
            at: dir,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path)
        let filename = String(format: "sample-%04d-%@.wav", listEnrollments(forID: validID).count + 1,
                              UUID().uuidString.prefix(8).lowercased())
        let url = dir.appendingPathComponent(filename)
        try Self.encodePCM16WAV(samples, sampleRate: 16_000).write(to: url, options: .atomic)
        try setPrivatePermissions(url)
        try refreshMetadataCount(forID: validID)
        return url
    }

    /// Copies an existing WAV audio file into the model's `enrollments/` folder (resampled to 16 kHz mono).
    @discardableResult
    public func importEnrollment(from sourceURL: URL, id: String, phrase: String, isPreset: Bool = false) throws -> URL {
        let validID = try Self.validatedID(id)
        let samples = try Self.loadAudio16kMono(from: sourceURL)
        return try saveEnrollment(samples: samples, id: validID, phrase: phrase, isPreset: isPreset)
    }

    /// Lists saved enrolment WAV files for `id`, sorted by filename.
    public func listEnrollments(forID id: String) -> [URL] {
        guard Self.isValidID(id) else { return [] }
        let dir = enrollmentsDirectory(forID: id)
        guard let urls = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else {
            return []
        }
        return urls.filter { $0.pathExtension.lowercased() == "wav" }.sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    /// Loads all saved enrolment clips for `id` as 16 kHz mono Float32 arrays.
    public func loadEnrollmentSamples(forID id: String) -> [[Float]] {
        listEnrollments(forID: id).compactMap { try? Self.loadAudio16kMono(from: $0) }
    }

    /// Deletes all saved enrolment WAV recordings for `id` while preserving any trained model weights.
    /// If the folder has no trained weights either, removes the empty model folder.
    public func deleteEnrollments(forID id: String) throws {
        let validID = try Self.validatedID(id)
        let modelDir = try containedModelDirectory(forID: validID)
        let dir = modelDir.appendingPathComponent(Self.enrollmentsFolderName, isDirectory: true)
        guard dir.standardizedFileURL.deletingLastPathComponent() == modelDir.standardizedFileURL else {
            throw Failure.unsafePath(dir.path)
        }
        if FileManager.default.fileExists(atPath: dir.path) {
            try FileManager.default.removeItem(at: dir)
        }
        if FileManager.default.fileExists(atPath: weightsURL(forID: validID).path) {
            try refreshMetadataCount(forID: validID)
        } else if FileManager.default.fileExists(atPath: modelDir.path) {
            try FileManager.default.removeItem(at: modelDir)
        }
    }

    /// Deletes an entire custom model folder (weights, metadata, and any enrolment recordings).
    public func deleteModel(forID id: String) throws {
        let validID = try Self.validatedID(id)
        let dir = try containedModelDirectory(forID: validID)
        if FileManager.default.fileExists(atPath: dir.path) {
            try FileManager.default.removeItem(at: dir)
        }
    }

    // MARK: - Helpers

    private func containedModelDirectory(forID validID: String) throws -> URL {
        let dir = customRoot.appendingPathComponent(validID, isDirectory: true)
        guard dir.standardizedFileURL.deletingLastPathComponent() == customRoot.standardizedFileURL else {
            throw Failure.unsafePath(dir.path)
        }
        return dir
    }

    private func writeMetadata(_ record: CustomWakeRecord) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(record).write(to: metadataURL(forID: record.id), options: .atomic)
    }

    private func refreshMetadataCount(forID id: String) throws {
        guard let current = loadRecord(id: id) else { return }
        let updated = CustomWakeRecord(
            id: current.id, phrase: current.phrase, isPreset: current.isPreset,
            recommendedThreshold: current.recommendedThreshold,
            createdAt: current.createdAt, updatedAt: current.updatedAt,
            trained: resolvedWeightsURL(forID: id) != nil,
            enrollmentCount: listEnrollments(forID: id).count)
        try writeMetadata(updated)
    }

    private static func bundledResourceDirectories() -> [URL] {
        var bundles: [URL] = []
        for owner in [Bundle.main, Bundle(for: BundleMarker.self)] {
            if let resources = owner.resourceURL {
                bundles.append(resources.appendingPathComponent(resourceBundleName))
            }
            bundles.append(owner.bundleURL.appendingPathComponent(resourceBundleName))
            bundles.append(owner.bundleURL.deletingLastPathComponent().appendingPathComponent(resourceBundleName))
        }
        var directories: [URL] = []
        for url in bundles {
            if let resourceURL = Bundle(url: url)?.resourceURL {
                directories.append(resourceURL)
            }
            directories.append(url)
        }
        // Development builds run from a checkout (Sources/VoiceKit/Wake/CustomWakeStore.swift -> Sources/VoiceKit/Resources).
        directories.append(
            URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent()
                .deletingLastPathComponent()
                .appendingPathComponent("Resources", isDirectory: true)
        )
        return directories
    }

    private final class BundleMarker {}

    private func setPrivatePermissions(_ url: URL) throws {
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    private static func isLowerAlphaNum(_ scalar: UnicodeScalar) -> Bool {
        ("a"..."z").contains(scalar) || ("0"..."9").contains(scalar)
    }

    /// Encodes mono Float32 samples into PCM16 WAV data at `sampleRate`.
    public static func encodePCM16WAV(_ samples: [Float], sampleRate: Int = 16_000) -> Data {
        var data = Data(capacity: 44 + samples.count * 2)
        func append<T: FixedWidthInteger>(_ value: T) {
            var le = value.littleEndian
            withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
        }
        data.append(contentsOf: "RIFF".utf8)
        append(UInt32(36 + samples.count * 2))
        data.append(contentsOf: "WAVEfmt ".utf8)
        append(UInt32(16))
        append(UInt16(1))
        append(UInt16(1))
        append(UInt32(sampleRate))
        append(UInt32(sampleRate * 2))
        append(UInt16(2))
        append(UInt16(16))
        data.append(contentsOf: "data".utf8)
        append(UInt32(samples.count * 2))
        for sample in samples {
            let clipped = max(-1, min(1, sample.isFinite ? sample : 0))
            append(Int16((clipped * (clipped < 0 ? 32768 : 32767)).rounded()))
        }
        return data
    }

    /// Reads an audio file and resamples to 16 kHz mono Float32.
    public static func loadAudio16kMono(from url: URL) throws -> [Float] {
        let file = try AVAudioFile(forReading: url)
        let format = file.processingFormat
        let ch = Int(format.channelCount)
        let chunk: AVAudioFrameCount = 1 << 18
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: chunk) else {
            throw WakeDetectorError.invalidAudio
        }
        var mono: [Float] = []
        mono.reserveCapacity(Int(file.length))
        while file.framePosition < file.length {
            try file.read(into: buffer, frameCount: chunk)
            guard buffer.frameLength > 0, let channels = buffer.floatChannelData else { break }
            let count = Int(buffer.frameLength)
            if ch == 1 {
                mono.append(contentsOf: UnsafeBufferPointer(start: channels[0], count: count))
            } else {
                for idx in 0..<count {
                    var sum: Float = 0
                    for c in 0..<ch { sum += channels[c][idx] }
                    mono.append(sum / Float(ch))
                }
            }
        }
        if format.sampleRate == 16_000 { return mono }
        return try resampleTo16k(mono, from: format.sampleRate)
    }

    public static func resampleTo16k(_ mono: [Float], from rate: Double) throws -> [Float] {
        guard !mono.isEmpty else { return [] }
        if rate == 16_000 { return mono }
        guard
            let source = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 1, interleaved: false),
            let target = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false),
            let converter = AVAudioConverter(from: source, to: target),
            let input = AVAudioPCMBuffer(pcmFormat: source, frameCapacity: AVAudioFrameCount(mono.count)),
            let output = AVAudioPCMBuffer(
                pcmFormat: target,
                frameCapacity: AVAudioFrameCount(Double(mono.count) * 16_000 / rate) + 1024)
        else { throw WakeDetectorError.invalidAudio }
        mono.withUnsafeBufferPointer { input.floatChannelData![0].update(from: $0.baseAddress!, count: mono.count) }
        input.frameLength = AVAudioFrameCount(mono.count)
        var supplied = false
        var failure: NSError?
        let status = converter.convert(to: output, error: &failure) { _, inputStatus in
            if supplied {
                inputStatus.pointee = .endOfStream
                return nil
            }
            supplied = true
            inputStatus.pointee = .haveData
            return input
        }
        if status == .error { throw failure ?? WakeDetectorError.invalidAudio }
        return Array(UnsafeBufferPointer(start: output.floatChannelData![0], count: Int(output.frameLength)))
    }
}
