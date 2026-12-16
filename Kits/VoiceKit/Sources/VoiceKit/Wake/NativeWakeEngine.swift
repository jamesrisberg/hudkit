import Accelerate
import Foundation

/// Serialized weights for a native 2-layer MLP wake classifier head trained on openWakeWord
/// speech embeddings (`Linear(1536 -> H) -> LayerNorm -> ReLU -> Linear(H -> H) -> LayerNorm ->
/// ReLU -> Linear(H -> 1) -> Sigmoid`).
///
/// Stored as a compact binary blob (`WAKE` magic + JSON header + raw little-endian Float32
/// tensors, ~410 KB for `hiddenDim = 64`), avoiding any ONNX protobuf exporter in Swift.
public struct WakeMLPWeights: Equatable, Sendable {
    public static let formatVersion = 1
    public static let defaultInputDim = WakeFeaturePipeline.defaultFeatureFrames * WakeFeaturePipeline.embeddingSize
    private static let magic: [UInt8] = Array("WAKE".utf8)

    public let phrase: String
    public let inputDim: Int
    public let hiddenDim: Int
    public let recommendedThreshold: Double
    /// Row-major `[hiddenDim, inputDim]`.
    public let fc1Weight: [Float]
    public let fc1Bias: [Float]
    public let ln1Weight: [Float]
    public let ln1Bias: [Float]
    /// Row-major `[hiddenDim, hiddenDim]`.
    public let fc2Weight: [Float]
    public let fc2Bias: [Float]
    public let ln2Weight: [Float]
    public let ln2Bias: [Float]
    /// `[hiddenDim]` (single output row).
    public let fc3Weight: [Float]
    public let fc3Bias: Float

    public init(
        phrase: String,
        inputDim: Int = defaultInputDim,
        hiddenDim: Int,
        recommendedThreshold: Double = 0.70,
        fc1Weight: [Float], fc1Bias: [Float],
        ln1Weight: [Float], ln1Bias: [Float],
        fc2Weight: [Float], fc2Bias: [Float],
        ln2Weight: [Float], ln2Bias: [Float],
        fc3Weight: [Float], fc3Bias: Float
    ) throws {
        guard inputDim > 0, hiddenDim > 0,
              fc1Weight.count == hiddenDim * inputDim, fc1Bias.count == hiddenDim,
              ln1Weight.count == hiddenDim, ln1Bias.count == hiddenDim,
              fc2Weight.count == hiddenDim * hiddenDim, fc2Bias.count == hiddenDim,
              ln2Weight.count == hiddenDim, ln2Bias.count == hiddenDim,
              fc3Weight.count == hiddenDim, fc3Bias.isFinite
        else { throw Failure.invalidDimensions }
        self.phrase = phrase
        self.inputDim = inputDim
        self.hiddenDim = hiddenDim
        self.recommendedThreshold = recommendedThreshold
        self.fc1Weight = fc1Weight
        self.fc1Bias = fc1Bias
        self.ln1Weight = ln1Weight
        self.ln1Bias = ln1Bias
        self.fc2Weight = fc2Weight
        self.fc2Bias = fc2Bias
        self.ln2Weight = ln2Weight
        self.ln2Bias = ln2Bias
        self.fc3Weight = fc3Weight
        self.fc3Bias = fc3Bias
    }

    public enum Failure: LocalizedError, Equatable {
        case invalidDimensions, corruptFile(String)
        public var errorDescription: String? {
            switch self {
            case .invalidDimensions: return "The wake classifier weights have mismatched layer sizes."
            case .corruptFile(let detail): return "The wake classifier file is unreadable: \(detail)"
            }
        }
    }

    private struct Header: Codable {
        let version: Int
        let phrase: String
        let inputDim: Int
        let hiddenDim: Int
        let recommendedThreshold: Double
    }

    /// Encodes the header + float32 tensors into compact binary format.
    public func encoded() throws -> Data {
        let header = Header(
            version: Self.formatVersion, phrase: phrase, inputDim: inputDim,
            hiddenDim: hiddenDim, recommendedThreshold: recommendedThreshold)
        let headerJSON = try JSONEncoder().encode(header)
        let floatCount = fc1Weight.count + fc1Bias.count + ln1Weight.count + ln1Bias.count
            + fc2Weight.count + fc2Bias.count + ln2Weight.count + ln2Bias.count
            + fc3Weight.count + 1
        var data = Data(capacity: 8 + headerJSON.count + floatCount * 4)
        data.append(contentsOf: Self.magic)
        var headerLen = UInt32(headerJSON.count).littleEndian
        withUnsafeBytes(of: &headerLen) { data.append(contentsOf: $0) }
        data.append(headerJSON)
        func appendFloats(_ array: [Float]) {
            array.withUnsafeBufferPointer { buf in
                for value in buf {
                    var bits = value.bitPattern.littleEndian
                    withUnsafeBytes(of: &bits) { data.append(contentsOf: $0) }
                }
            }
        }
        appendFloats(fc1Weight)
        appendFloats(fc1Bias)
        appendFloats(ln1Weight)
        appendFloats(ln1Bias)
        appendFloats(fc2Weight)
        appendFloats(fc2Bias)
        appendFloats(ln2Weight)
        appendFloats(ln2Bias)
        appendFloats(fc3Weight)
        appendFloats([fc3Bias])
        return data
    }

    /// Decodes weights from the compact binary format.
    public static func decode(from data: Data) throws -> WakeMLPWeights {
        guard data.count >= 8, Array(data.prefix(4)) == magic else {
            throw Failure.corruptFile("bad magic header")
        }
        let headerLenU32 = data.subdata(in: 4..<8).withUnsafeBytes {
            UInt32(littleEndian: $0.load(as: UInt32.self))
        }
        guard headerLenU32 > 0, headerLenU32 <= 1_048_576 else {
            throw Failure.corruptFile("invalid header length")
        }
        let headerLen = Int(headerLenU32)
        let (payloadOffset, headerOverflow) = 8.addingReportingOverflow(headerLen)
        guard !headerOverflow, payloadOffset <= data.count else {
            throw Failure.corruptFile("truncated header")
        }
        let header: Header
        do {
            header = try JSONDecoder().decode(Header.self, from: data.subdata(in: 8..<payloadOffset))
        } catch {
            throw Failure.corruptFile("invalid header JSON")
        }
        guard header.version == formatVersion,
              header.inputDim > 0, header.inputDim <= 65_536,
              header.hiddenDim > 0, header.hiddenDim <= 4_096 else {
            throw Failure.corruptFile("unsupported version or dimensions")
        }
        let h = header.hiddenDim
        let d = header.inputDim
        let (hd, o1) = h.multipliedReportingOverflow(by: d)
        let (hh, o2) = h.multipliedReportingOverflow(by: h)
        let (h7, o3) = h.multipliedReportingOverflow(by: 7)
        let (s1, o4) = hd.addingReportingOverflow(hh)
        let (s2, o5) = s1.addingReportingOverflow(h7)
        let (expectedFloats, o6) = s2.addingReportingOverflow(1)
        let (payloadBytes, o7) = expectedFloats.multipliedReportingOverflow(by: 4)
        let (expectedTotal, o8) = payloadOffset.addingReportingOverflow(payloadBytes)
        guard !(o1 || o2 || o3 || o4 || o5 || o6 || o7 || o8), data.count == expectedTotal else {
            throw Failure.corruptFile("unexpected payload size")
        }
        var cursor = payloadOffset
        func readFloats(_ count: Int) -> [Float] {
            var out = [Float](repeating: 0, count: count)
            data.withUnsafeBytes { raw in
                let base = raw.baseAddress!.advanced(by: cursor)
                for i in 0..<count {
                    let bits = base.loadUnaligned(fromByteOffset: i * 4, as: UInt32.self)
                    out[i] = Float(bitPattern: UInt32(littleEndian: bits))
                }
            }
            cursor += count * 4
            return out
        }
        let fc1W = readFloats(h * d)
        let fc1B = readFloats(h)
        let ln1W = readFloats(h)
        let ln1B = readFloats(h)
        let fc2W = readFloats(h * h)
        let fc2B = readFloats(h)
        let ln2W = readFloats(h)
        let ln2B = readFloats(h)
        let fc3W = readFloats(h)
        let fc3B = readFloats(1)[0]
        return try WakeMLPWeights(
            phrase: header.phrase, inputDim: d, hiddenDim: h,
            recommendedThreshold: header.recommendedThreshold,
            fc1Weight: fc1W, fc1Bias: fc1B, ln1Weight: ln1W, ln1Bias: ln1B,
            fc2Weight: fc2W, fc2Bias: fc2B, ln2Weight: ln2W, ln2Bias: ln2B,
            fc3Weight: fc3W, fc3Bias: fc3B)
    }

    public func write(to url: URL) throws {
        try encoded().write(to: url, options: .atomic)
    }

    public static func load(from url: URL) throws -> WakeMLPWeights {
        try decode(from: Data(contentsOf: url))
    }
}

/// Pure-Swift + Accelerate (`vDSP`) forward pass for `WakeMLPWeights`. Scores a single
/// 1536-element feature window in under 0.05 ms on Apple Silicon with zero allocations per call.
/// Not thread-safe on its own; callers serialize access (for example, inside `NativeWakeEngine`).
public final class WakeMLPScorer {
    public let weights: WakeMLPWeights
    private var h1: [Float]
    private var h2: [Float]
    private var scratch: [Float]

    public init(weights: WakeMLPWeights) {
        self.weights = weights
        self.h1 = [Float](repeating: 0, count: weights.hiddenDim)
        self.h2 = [Float](repeating: 0, count: weights.hiddenDim)
        self.scratch = [Float](repeating: 0, count: weights.hiddenDim)
    }

    /// Scores one flattened feature window of length `weights.inputDim`; returns probability in 0...1.
    public func score(_ input: [Float]) -> Float {
        precondition(input.count == weights.inputDim)
        let h = weights.hiddenDim
        let d = weights.inputDim

        // Layer 1: h1 = fc1Weight * input + fc1Bias
        linear(input: input, inputDim: d, weight: weights.fc1Weight, bias: weights.fc1Bias, outDim: h, output: &h1)
        layerNormReLU(values: &h1, weight: weights.ln1Weight, bias: weights.ln1Bias)

        // Layer 2: h2 = fc2Weight * h1 + fc2Bias
        linear(input: h1, inputDim: h, weight: weights.fc2Weight, bias: weights.fc2Bias, outDim: h, output: &h2)
        layerNormReLU(values: &h2, weight: weights.ln2Weight, bias: weights.ln2Bias)

        // Output layer: logit = dot(fc3Weight, h2) + fc3Bias
        var dot: Float = 0
        vDSP_dotpr(weights.fc3Weight, 1, h2, 1, &dot, vDSP_Length(h))
        let logit = dot + weights.fc3Bias
        guard logit.isFinite else { return 0 }
        // Stable sigmoid
        if logit >= 0 {
            let e = exp(-logit)
            return 1 / (1 + e)
        } else {
            let e = exp(logit)
            return e / (1 + e)
        }
    }

    private func linear(
        input: [Float], inputDim: Int, weight: [Float], bias: [Float], outDim: Int, output: inout [Float]
    ) {
        let len = vDSP_Length(inputDim)
        input.withUnsafeBufferPointer { inPtr in
            weight.withUnsafeBufferPointer { wPtr in
                let inBase = inPtr.baseAddress!
                let wBase = wPtr.baseAddress!
                for row in 0..<outDim {
                    var acc: Float = 0
                    vDSP_dotpr(wBase.advanced(by: row * inputDim), 1, inBase, 1, &acc, len)
                    output[row] = acc + bias[row]
                }
            }
        }
    }

    private func layerNormReLU(values: inout [Float], weight: [Float], bias: [Float]) {
        let n = vDSP_Length(values.count)
        var mean: Float = 0
        vDSP_meanv(values, 1, &mean, n)
        var negMean = -mean
        vDSP_vsadd(values, 1, &negMean, &scratch, 1, n)
        var sumSq: Float = 0
        vDSP_svesq(scratch, 1, &sumSq, n)
        let invStd = 1 / sqrt(sumSq / Float(values.count) + 1e-5)
        for i in 0..<values.count {
            let v = scratch[i] * invStd * weight[i] + bias[i]
            values[i] = v > 0 ? v : 0
        }
    }
}

/// Streaming wake-word scoring engine combining the shared `WakeFeaturePipeline` with a native
/// Accelerate `WakeMLPScorer` head. Drop-in `WakeScoringEngine` for `InProcessWakeDetector`.
public actor NativeWakeEngine: WakeScoringEngine {
    public static let frameSamples = WakeFeaturePipeline.frameSamples

    private let pipeline: WakeFeaturePipeline
    private let scorer: WakeMLPScorer

    public init(featuresDirectory: URL, weights: WakeMLPWeights) throws {
        let embSize = WakeFeaturePipeline.embeddingSize
        guard weights.inputDim > 0, weights.inputDim % embSize == 0 else {
            throw WakeMLPWeights.Failure.invalidDimensions
        }
        let frames = weights.inputDim / embSize
        self.pipeline = try WakeFeaturePipeline(directory: featuresDirectory, featureFrames: frames)
        self.scorer = WakeMLPScorer(weights: weights)
    }

    public init(featuresDirectory: URL, weightsURL: URL) throws {
        let weights = try WakeMLPWeights.load(from: weightsURL)
        try self.init(featuresDirectory: featuresDirectory, weights: weights)
    }

    public func reset() async throws {
        try pipeline.reset()
    }

    public func score(_ frame: [Float]) async throws -> Float {
        guard let step = try pipeline.push(frame) else { return 0 }
        return step.ready ? scorer.score(step.window) : 0
    }
}
