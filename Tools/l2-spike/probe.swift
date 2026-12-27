import CoreML
import CryptoKit
import Foundation

// Loads a Core ML package the way the app would (compiled once to a fixed place), reports load time,
// where each operation runs, and the warm prediction time for one input shape.
func usage() -> Never {
    FileHandle.standardError.write(Data("Usage: probe PACKAGE COMPILED_DIR cpu_ne|cpu SHAPE(e.g. 1x3x736x1280) [RUNS > 0]\n".utf8))
    exit(2)
}

let arguments = CommandLine.arguments
guard (5...6).contains(arguments.count), ["cpu", "cpu_ne"].contains(arguments[3]),
      let runs = Int(arguments.count == 6 ? arguments[5] : "20"), runs > 0 else { usage() }
let dimensions = arguments[4].split(separator: "x", omittingEmptySubsequences: false)
let shape = dimensions.compactMap { Int($0) }
guard shape.count == dimensions.count, !shape.isEmpty, shape.allSatisfy({ $0 > 0 }) else { usage() }
let package = URL(filePath: arguments[1])
let compiledDirectory = URL(filePath: arguments[2], directoryHint: .isDirectory)
let units: MLComputeUnits = arguments[3] == "cpu" ? .cpuOnly : .cpuAndNeuralEngine

func ms(_ d: Duration) -> String { String(format: "%.0f ms", Double(d.components.seconds) * 1000 + Double(d.components.attoseconds) / 1e15) }

// A package can be replaced in place. Include every relative name and file's bytes, in stable order.
func modelDigest(_ url: URL) throws -> SHA256.Digest {
    let kind = try url.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey])
    var hash = SHA256()
    if kind.isDirectory == true {
        hash.update(data: Data([0]))
        let children = try FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: [.isDirectoryKey, .isRegularFileKey])
        for child in children.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            hash.update(data: Data(child.lastPathComponent.utf8) + [0])
            hash.update(data: Data(try modelDigest(child)))
        }
    } else if kind.isRegularFile == true {
        hash.update(data: Data([1]))
        hash.update(data: try Data(contentsOf: url, options: .mappedIfSafe))
    } else {
        throw CocoaError(.fileReadUnknown, userInfo: [NSFilePathErrorKey: url.path])
    }
    return hash.finalize()
}

let digest: String
do {
    digest = try modelDigest(package.resolvingSymlinksInPath()).map { String(format: "%02x", $0) }.joined()
} catch {
    FileHandle.standardError.write(Data("Cannot read \(package.path): \(error.localizedDescription)\n".utf8))
    exit(1)
}
let compiled = compiledDirectory.appending(path: "\(digest).mlmodelc")
if !FileManager.default.fileExists(atPath: compiled.path) {
    try FileManager.default.createDirectory(at: compiledDirectory, withIntermediateDirectories: true)
    let started = ContinuousClock.now
    let temporary = try MLModel.compileModel(at: package)
    try FileManager.default.moveItem(at: temporary, to: compiled)
    print("compiled to \(compiled.lastPathComponent) in \(ms(ContinuousClock.now - started))")
}
let configuration = MLModelConfiguration()
configuration.computeUnits = units
let loadStarted = ContinuousClock.now
let model = try await MLModel.load(contentsOf: compiled, configuration: configuration)
print("load (\(arguments[3])): \(ms(ContinuousClock.now - loadStarted))")

let plan = try await MLComputePlan.load(contentsOf: compiled, configuration: configuration)
if case .program(let program) = plan.modelStructure, let main = program.functions["main"] {
    var devices: [String: Int] = [:]
    var costs: [String: Double] = [:]
    for operation in main.block.operations {
        let device: String
        switch plan.deviceUsage(for: operation)?.preferred {
        case .cpu: device = "CPU"
        case .gpu: device = "GPU"
        case .neuralEngine: device = "ANE"
        default: device = "none"
        }
        devices[device, default: 0] += 1
        costs[device, default: 0] += plan.estimatedCost(of: operation)?.weight ?? 0
    }
    print("operations by device: \(devices.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value) (cost \(String(format: "%.0f%%", $0.value == 0 ? 0 : (costs[$0.key] ?? 0) * 100)))" }.joined(separator: ", "))")
}

let input = try MLMultiArray(shape: shape.map { NSNumber(value: $0) }, dataType: .float32)
for index in 0..<input.count { input[index] = NSNumber(value: Float.random(in: -1...1)) }
let name = model.modelDescription.inputDescriptionsByName.keys.first!
let provider = try MLDictionaryFeatureProvider(dictionary: [name: MLFeatureValue(multiArray: input)])
let firstStarted = ContinuousClock.now
_ = try model.prediction(from: provider)
print("first prediction \(arguments[4]): \(ms(ContinuousClock.now - firstStarted))")
var times: [Duration] = []
for _ in 0..<runs {
    let started = ContinuousClock.now
    _ = try model.prediction(from: provider)
    times.append(ContinuousClock.now - started)
}
times.sort()
print("warm prediction \(arguments[4]): p50 \(ms(times[times.count / 2])), min \(ms(times[0]))")
