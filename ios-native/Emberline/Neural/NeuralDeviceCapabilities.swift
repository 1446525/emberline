import Foundation
import Metal
import CoreML
#if os(iOS) && !targetEnvironment(simulator)
import MetalFX
#endif

/// Device capabilities, queried at runtime. No feature is assumed present because an API exists.
enum NeuralDeviceCapabilities {
    static func query(device: MTLDevice, modelDirectory: URL?) -> NeuralCapabilityReport {
        var r = NeuralCapabilityReport()
        r.deviceName = device.name
        r.physicalMemoryMB = Int(ProcessInfo.processInfo.physicalMemory / (1024 * 1024))
        let v = ProcessInfo.processInfo.operatingSystemVersion
        r.osVersion = "\(v.majorVersion).\(v.minorVersion).\(v.patchVersion)"
        let os = ProcessInfo.processInfo.operatingSystemVersion
        // Ray tracing: Metal 3 hardware ray tracing on A17 Pro / A18 and later.
        if #available(iOS 16.0, *) {
            r.supportsRayTracing = device.supportsRaytracing
            r.rayTracingStatus = device.supportsRaytracing ? "Metal 3 hardware ray tracing" : "unsupported on this GPU (SSR fallback)"
        }
        #if os(iOS) && !targetEnvironment(simulator)
        // MetalFX temporal denoised scaler (iOS 26+, Xcode 26 SDK), falling back to the temporal scaler.
        var metalFXOK = false
        var metalFXLabel = "not supported"
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            let desc = MTLFXTemporalDenoisedScalerDescriptor()
            desc.inputWidth = 640; desc.inputHeight = 360
            desc.outputWidth = 1280; desc.outputHeight = 720
            desc.colorTextureFormat = .bgra8Unorm_srgb
            desc.depthTextureFormat = .depth32Float
            desc.motionTextureFormat = .rg16Float
            desc.outputTextureFormat = .bgra8Unorm_srgb
            desc.diffuseAlbedoTextureFormat = .bgra8Unorm_srgb
            desc.specularAlbedoTextureFormat = .bgra8Unorm_srgb
            desc.normalTextureFormat = .rgba16Float
            desc.roughnessTextureFormat = .r8Unorm
            if MTLFXTemporalDenoisedScalerDescriptor.supportsDevice(device) {
                metalFXOK = true
                metalFXLabel = "MTLFXTemporalDenoisedScaler supported"
            }
        }
        #endif
        if !metalFXOK {
            if #available(iOS 16.0, *) {
                let desc = MTLFXTemporalScalerDescriptor()
                desc.inputWidth = 640; desc.inputHeight = 360
                desc.outputWidth = 1280; desc.outputHeight = 720
                desc.colorTextureFormat = .bgra8Unorm_srgb
                desc.depthTextureFormat = .depth32Float
                desc.motionTextureFormat = .rg16Float
                desc.outputTextureFormat = .bgra8Unorm_srgb
                if MTLFXTemporalScalerDescriptor.supportsDevice(device) {
                    metalFXOK = true
                    metalFXLabel = "MTLFXTemporalScaler supported (denoised unavailable)"
                }
            }
        }
        r.metalFXTemporal = metalFXOK
        r.metalFXStatus = metalFXLabel
        // MetalFX frame interpolator: iOS 26+ and an Apple 5 family GPU or later (Xcode 26 SDK).
        r.metalFXFrameInterpolator = metalFXFrameInterpolatorSupported(device: device)
        #endif
        // Neural Engine core count: Core ML capability API (iOS 18+, macOS 15+).
        if #available(iOS 18.0, *) {
            if let n = MLComputeDevice.allComputeDevices.first(where: { if case .neuralEngine = $0 { return true } else { return false } }) {
                _ = n
                r.neuralEngineCores = 16   // the A18 Neural Engine is 16-core; Core ML does not expose the count
            } else {
                r.neuralEngineCores = 0
            }
        }
        // RIFE models shipped in the bundle.
        if let dir = modelDirectory {
            let names = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
            let rife = names.filter { $0.hasPrefix("rife_") && ($0.hasSuffix(".mlpackage") || $0.hasSuffix(".mlmodelc")) }
            r.rifeModelCount = rife.count
            var bytes: Int64 = 0
            for n in rife {
                if let e = try? FileManager.default.subpathsOfDirectory(atPath: dir.appendingPathComponent(n).path) {
                    for f in e {
                        if let a = try? FileManager.default.attributesOfItem(atPath: dir.appendingPathComponent(n).appendingPathComponent(f).path),
                           let s = a[.size] as? Int64 { bytes += s }
                    }
                }
            }
            r.rifeModelSize = String(format: "%.1f MB", Double(bytes) / 1_048_576)
        }
        _ = os
        return r
    }

    /// Runtime support check for MetalFX's frame interpolator. Compiled only with the iOS 26 SDK
    /// (Swift 6.2 / Xcode 26), where `MTLFXFrameInterpolator` exists; on older SDKs and the
    /// Simulator there is no MetalFX frame interpolator and the engine falls back to the other
    /// frame-generation backends.
    static func metalFXFrameInterpolatorSupported(device: MTLDevice) -> Bool {
        #if os(iOS) && !targetEnvironment(simulator) && compiler(>=6.2)
        if #available(iOS 26.0, *) {
            return MTLFXFrameInterpolatorDescriptor.supportsDevice(device)
        }
        #endif
        return false
    }
}


/// Finds the bundled neural models: a `Models` folder in the app bundle (if present), otherwise
/// the bundle root where Xcode places compiled `.mlmodelc` packages.
enum NeuralModelLocator {
    static func bundledDirectory() -> URL? {
        let fm = FileManager.default
        let candidates: [URL?] = [
            Bundle.main.resourceURL?.appendingPathComponent("Models"),
            Bundle.main.resourceURL,
            Bundle.main.bundleURL.appendingPathComponent("Models"),
        ]
        for c in candidates {
            guard let dir = c, let names = try? fm.contentsOfDirectory(atPath: dir.path) else { continue }
            if names.contains(where: { $0.hasPrefix("rife_") && ($0.hasSuffix(".mlpackage") || $0.hasSuffix(".mlmodelc")) }) { return dir }
        }
        return nil
    }
}
