//
//  LCAppInstaller.swift
//  LCRemoteAddOn
//
//  IPA install / uninstall helpers used by the REST layer (Add-On build).
//  Same steps as the original in-app version (unzip -> locate .app -> move into LCPath.bundlePath
//  -> patchExecAndSignIfNeed), but the in-memory LCAppModel / DataManager list is internal to
//  LiveContainerSwiftUI and cannot be linked from a dylib. The Add-On keeps no UI list: it rescans
//  the Applications folders on every API call (LCRemoteAppStore). Newly installed apps therefore
//  show up in the API immediately; LiveContainer's own UI list picks them up after a restart.
//

import Foundation

enum LCAppInstallerError: LocalizedError {
    case decompressFailed
    case noAppBundle
    case cannotReadInfo
    case moveFailed(String)
    case signFailed(String)

    var errorDescription: String? {
        switch self {
        case .decompressFailed: return "IPA extraction failed (not a valid zip, or out of disk space)"
        case .noAppBundle: return "no .app found inside Payload"
        case .cannotReadInfo: return "cannot read the .app Info.plist"
        case .moveFailed(let m): return "failed to move into Applications: \(m)"
        case .signFailed(let m): return "signing failed: \(m)"
        }
    }
}

@MainActor
enum LCAppInstaller {

    /// Installs an IPA. With replaceExisting=false, the same bundleId is kept side by side in a timestamped directory.
    static func install(ipa: URL,
                        replaceExisting: Bool = true,
                        progressHandler: ((Double) -> Void)? = nil) async throws -> LCAppInfo {
        let fm = FileManager.default
        let tmpRoot = fm.temporaryDirectory
        let payloadPath = tmpRoot.appendingPathComponent("Payload")
        if fm.fileExists(atPath: payloadPath.path) {
            try? fm.removeItem(at: payloadPath)
        }

        let progress = Progress.discreteProgress(totalUnitCount: 100)
        let rc: Int32 = await withCheckedContinuation { (c: CheckedContinuation<Int32, Never>) in
            DispatchQueue.global(qos: .userInitiated).async {
                c.resume(returning: extract(ipa.path, tmpRoot.path, progress))
            }
        }
        guard rc == 0 else { throw LCAppInstallerError.decompressFailed }

        let payloadContents = (try? fm.contentsOfDirectory(atPath: payloadPath.path)) ?? []
        guard let bundleName = payloadContents.first(where: { $0.hasSuffix(".app") }) else {
            throw LCAppInstallerError.noAppBundle
        }
        let srcBundle = payloadPath.appendingPathComponent(bundleName)

        guard let newInfo = LCAppInfo(bundlePath: srcBundle.path),
              let bundleId = newInfo.bundleIdentifier() else {
            throw LCAppInstallerError.cannotReadInfo
        }

        let safeName = bundleId.filter { $0.isASCII }
        var relativePath = "\(safeName).app"
        var dest = LCRemotePaths.bundlePath.appendingPathComponent(relativePath)
        try? fm.createDirectory(at: LCRemotePaths.bundlePath, withIntermediateDirectories: true)

        if fm.fileExists(atPath: dest.path) {
            if replaceExisting {
                try? fm.removeItem(at: dest)
            } else {
                relativePath = "\(safeName)_\(Int(CFAbsoluteTimeGetCurrent())).app"
                dest = LCRemotePaths.bundlePath.appendingPathComponent(relativePath)
            }
        }

        do {
            try fm.moveItem(at: srcBundle, to: dest)
        } catch {
            throw LCAppInstallerError.moveFailed(error.localizedDescription)
        }
        try? fm.removeItem(at: payloadPath)

        guard let finalNewApp = LCAppInfo(bundlePath: dest.path) else {
            throw LCAppInstallerError.cannotReadInfo
        }
        finalNewApp.relativeBundlePath = relativePath
        finalNewApp.isShared = false
        finalNewApp.spoofSDKVersion = true
        finalNewApp.installationDate = Date.now

        // Sign with ZSign, same as the UI flow; on failure keep the app anyway (as tolerant as the original implementation)
        let signResult: (Bool, String?) = await withCheckedContinuation { c in
            finalNewApp.patchExecAndSignIfNeed(completionHandler: { success, error in
                c.resume(returning: (success, error))
            }, progressHandler: { _ in }, forceSign: false)
        }
        if !signResult.0 {
            LCRemoteLogStore.shared.append("install \(bundleId): sign failed: \(signResult.1 ?? "unknown")",
                                           src: "api")
        }

        _ = LCRemoteAppStore.scan()   // refresh the bundle-id cache
        LCRemoteLogStore.shared.append("installed \(bundleId) -> \(relativePath)", src: "api")
        progressHandler?(1.0)
        return finalNewApp
    }

    /// Uninstall: remove the bundle, optionally its data containers.
    @discardableResult
    static func uninstall(bundleId: String, removeData: Bool) throws -> [String: Any] {
        let fm = FileManager.default
        guard let appInfo = LCRemoteAppStore.find(bundleId), let bundlePath = appInfo.bundlePath() else {
            throw NSError(domain: "LCRemote", code: 404,
                          userInfo: [NSLocalizedDescriptionKey: "app not found: \(bundleId)"])
        }
        let containers = LCRemoteAppStore.containerInfos(of: appInfo)
        try fm.removeItem(atPath: bundlePath)

        var removedData: [String] = []
        if removeData {
            for container in containers {
                let folder = container.folderName
                guard !folder.isEmpty else { continue }
                try? fm.removeItem(at: container.containerURL)
                removedData.append(folder)
            }
        }
        _ = LCRemoteAppStore.scan()
        LCRemoteLogStore.shared.append("uninstalled \(bundleId) (data=\(removeData), containers=\(removedData.count))",
                                       src: "api")
        return ["bundleId": bundleId, "removedDataFolders": removedData]
    }

    /// For listings: short summary of one app
    @MainActor
    static func summary(of info: LCAppInfo) -> [String: Any] {
        var d: [String: Any] = [
            "bundleId": info.bundleIdentifier() ?? "",
            "name": info.displayName() ?? "",
            "version": info.version() ?? "",
            "relativePath": info.relativeBundlePath ?? "",
            "path": info.bundlePath() ?? "",
            "isHidden": info.isHidden,
            "isShared": info.isShared,
            "containers": LCRemoteAppStore.containerInfos(of: info).map { $0.json },
            "isAppRunning": LCRemoteAppStore.isRunning(info)
        ]
        if let last = info.lastLaunched {
            d["lastLaunched"] = ISO8601DateFormatter().string(from: last as Date)
        }
        if let inst = info.installationDate {
            d["installationDate"] = ISO8601DateFormatter().string(from: inst as Date)
        }
        return d
    }
}
