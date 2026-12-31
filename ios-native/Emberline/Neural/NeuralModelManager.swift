import Foundation
import CoreML

/// Manages the bundled Core ML models. All models ship inside the app bundle (no download).
/// The model manager records provenance and checks that each package actually loads.
final class NeuralModelManager {
    struct ModelInfo {
        var name: String
        var source: String
        var license: String
        var sizeMB: Double
        var loaded: Bool
        var error: String?
    }

    let modelDirectory: URL?
    private(set) var models: [ModelInfo] = []
    private var loaded: [String: MLModel] = [:]

    init(modelDirectory: URL?) {
        self.modelDirectory = modelDirectory
        discover()
    }

    private func discover() {
        guard let dir = modelDirectory,
              let names = try? FileManager.default.contentsOfDirectory(atPath: dir.path) else { return }
        for n in names.sorted() where n.hasSuffix(".mlpackage") || n.hasSuffix(".mlmodelc") {
            let url = dir.appendingPathComponent(n)
            let size = directorySize(url)
            if n.hasPrefix("pipersr_") {
                models.append(ModelInfo(name: n, source: "ModelPiper PiperSR-2x (ANE super-resolution, CC BY 4.0)",
                                        license: "CC BY 4.0", sizeMB: size, loaded: false, error: nil))
            } else {
                models.append(ModelInfo(name: n, source: "hzwer/Practical-RIFE 4.25 Lite (rife-4.25-lite-fp16, fastforks conversion)",
                                        license: "MIT", sizeMB: size, loaded: false, error: nil))
            }
        }
    }

    private func directorySize(_ url: URL) -> Double {
        var bytes: Int64 = 0
        if let e = try? FileManager.default.subpathsOfDirectory(atPath: url.path) {
            for f in e {
                if let a = try? FileManager.default.attributesOfItem(atPath: url.appendingPathComponent(f).path),
                   let s = a[.size] as? Int64 { bytes += s }
            }
        }
        return Double(bytes) / 1_048_576.0
    }

    var activeModelName: String {
        if let m = models.first(where: { $0.loaded }) { return m.name }
        return models.isEmpty ? "none bundled" : "not loaded"
    }

    var totalSizeMB: Double { models.reduce(0) { $0 + $1.sizeMB } }

    /// Loads every bundled model once to verify it actually works on this device. Returns the
    /// names that loaded.
    @discardableResult
    func validateAll() -> [String] {
        var ok: [String] = []
        for i in models.indices {
            guard let dir = modelDirectory else { continue }
            let url = dir.appendingPathComponent(models[i].name)
            do {
                let cfg = MLModelConfiguration()
                cfg.computeUnits = .all
                let m = try MLModel(contentsOf: url, configuration: cfg)
                loaded[models[i].name] = m
                models[i].loaded = true
                models[i].error = nil
                ok.append(models[i].name)
            } catch {
                models[i].loaded = false
                models[i].error = error.localizedDescription
            }
        }
        return ok
    }

    func model(named name: String) -> MLModel? { loaded[name] }
}
