//
//  LCRemoteSupport.swift
//  LCRemoteAddOn
//
//  Host-side shims for the Add-On build. The original remote-control code lived inside the
//  LiveContainerSwiftUI module and used internal Swift types (LCPath, DataManager, LCAppModel,
//  LCContainer). A dylib cannot link those, so this file re-implements the small surface the
//  remote API needs on top of exported ObjC classes (LCAppInfo / LCUtils / LCSharedUtils)
//  and plain file-system scans.
//

import Foundation
import UIKit
import SwiftUI

// MARK: - Paths (mirror of LiveContainer's internal LCPath)

enum LCRemotePaths {
    static let docPath: URL = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).last!
    static let bundlePath = docPath.appendingPathComponent("Applications")
    static let dataPath = docPath.appendingPathComponent("Data/Application")
    static let tweakPath = docPath.appendingPathComponent("Tweaks")

    static let groupDocPath: URL = {
        if let g = LCSharedUtils.appGroupPath() {
            return g.appendingPathComponent("LiveContainer")
        }
        if let g = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: "group.com.SideStore.SideStore") {
            return g.appendingPathComponent("LiveContainer")
        }
        return docPath
    }()
    static let groupBundlePath = groupDocPath.appendingPathComponent("Applications")
    static let groupDataPath = groupDocPath.appendingPathComponent("Data/Application")
    static let groupTweakPath = groupDocPath.appendingPathComponent("Tweaks")
}

// MARK: - App-group defaults (same suite as LCUtils.appGroupUserDefault)

enum LCRemoteGroup {
    static let defaults: UserDefaults = {
        if let id = LCSharedUtils.appGroupID() as String?, let d = UserDefaults(suiteName: id) {
            return d
        }
        return .standard
    }()
}

// MARK: - App registry

/// Subset of LCContainer the remote API uses (folderName / name / containerURL).
struct LCRemoteContainerInfo {
    let folderName: String
    let name: String
    let containerURL: URL

    var json: [String: Any] { ["folderName": folderName, "name": name] }
}

@MainActor
enum LCRemoteAppStore {
    private static var cache: [String: LCAppInfo] = [:]

    /// Re-scans Documents/Applications and the shared app-group Applications folder, like
    /// LiveContainerSwiftUIApp.init does at launch. Results are cached by bundle id for the
    /// lifetime of the lookup (fresh LCAppInfo objects are re-read from disk each scan).
    static func scan(refresh: Bool = true) -> [LCAppInfo] {
        if !refresh, !cache.isEmpty { return Array(cache.values) }
        let fm = FileManager.default
        var out: [LCAppInfo] = []
        var newCache: [String: LCAppInfo] = [:]

        func scanFolder(_ dir: URL, isShared: Bool) {
            guard let names = try? fm.contentsOfDirectory(atPath: dir.path) else { return }
            for n in names where n.hasSuffix(".app") {
                let path = dir.appendingPathComponent(n).path
                guard let info = LCAppInfo(bundlePath: path) else { continue }
                info.relativeBundlePath = n
                info.isShared = isShared
                out.append(info)
                if let bid = info.bundleIdentifier(), !bid.isEmpty { newCache[bid] = info }
            }
        }

        try? fm.createDirectory(at: LCRemotePaths.bundlePath, withIntermediateDirectories: true)
        scanFolder(LCRemotePaths.bundlePath, isShared: false)
        if LCRemotePaths.groupDocPath != LCRemotePaths.docPath {
            try? fm.createDirectory(at: LCRemotePaths.groupBundlePath, withIntermediateDirectories: true)
            scanFolder(LCRemotePaths.groupBundlePath, isShared: true)
        }
        cache = newCache
        return out
    }

    static func find(_ bundleId: String) -> LCAppInfo? {
        if let cached = cache[bundleId] { return cached }
        _ = scan()
        return cache[bundleId]
    }

    static func isRunning(_ info: LCAppInfo) -> Bool {
        guard let bid = info.bundleIdentifier() else { return false }
        let winBundle = (info.relativeBundlePath ?? "").replacingOccurrences(of: ".app", with: "")
        return LCWindowManager.windows().contains {
            $0.isRunning && ($0.bundleId.hasPrefix(bid) || (!winBundle.isEmpty && $0.bundleId.hasPrefix(winBundle)))
        }
    }

    /// Same conversion as LCAppInfo.containers (LCContainer.swift): containerInfo dict array,
    /// with the legacy dataUUID fallback and bookmark-based external container resolution.
    static func containerInfos(of info: LCAppInfo) -> [LCRemoteContainerInfo] {
        var dicts: [[String: Any]] = (info.containerInfo as? [[String: Any]]) ?? []
        if dicts.isEmpty, let old = info.dataUUID, !old.isEmpty {
            dicts = [["folderName": old, "name": old]]
        }
        let base = info.isShared ? LCRemotePaths.groupDataPath : LCRemotePaths.dataPath
        return dicts.map { d in
            let folder = (d["folderName"] as? String) ?? "ERROR"
            let name = (d["name"] as? String) ?? "ERROR"
            var url = base.appendingPathComponent(folder)
            if let bookmark = d["bookmarkData"] as? Data {
                var stale = false
                if let resolved = try? URL(resolvingBookmarkData: bookmark, options: [], relativeTo: nil, bookmarkDataIsStale: &stale) {
                    url = resolved
                }
            }
            return LCRemoteContainerInfo(folderName: folder, name: name, containerURL: url)
        }
    }

    /// Mirrors LCContainer.makeLCContainerInfoPlist: creates the container folder and its metadata plist.
    static func createContainer(folderName: String, name: String, appIdentifier: String, isShared: Bool) {
        let base = isShared ? LCRemotePaths.groupDataPath : LCRemotePaths.dataPath
        let dir = base.appendingPathComponent(folderName)
        let fm = FileManager.default
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let plist: [String: Any] = [
            "appIdentifier": appIdentifier,
            "name": name,
            "keychainGroupId": Int.random(in: 0..<128),
            "isolateAppGroup": false,
            "spoofIdentifierForVendor": false,
        ]
        let data = try? PropertyListSerialization.data(fromPropertyList: plist, format: .binary, options: 0)
        try? data?.write(to: dir.appendingPathComponent("LCContainerInfo.plist"))
    }
}

// MARK: - Launch helper (mirror of LCAppModel.runApp, simplified for the Add-On)

struct LCRemoteLaunchError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

@MainActor
enum LCRemoteLauncher {
    static func shouldLaunchInMultitask(_ info: LCAppInfo) -> Bool {
        if info.multitaskSpecified == .yes { return true }
        if info.multitaskSpecified == .default {
            return UserDefaults.standard.bool(forKey: "LCLaunchInMultitaskMode")
        }
        return false
    }

    static func launch(info: LCAppInfo, multitask: Bool?, container: String?, urlStr: String?) async throws {
        // 1) make sure the app has a container (a freshly installed app may have none yet)
        var containers = LCRemoteAppStore.containerInfos(of: info)
        if containers.isEmpty {
            let newName = UUID().uuidString
            LCRemoteAppStore.createContainer(folderName: newName, name: newName,
                                             appIdentifier: info.bundleIdentifier() ?? "", isShared: info.isShared)
            info.containerInfo = [["folderName": newName, "name": newName]]
            info.dataUUID = newName
            info.save()
            containers = LCRemoteAppStore.containerInfos(of: info)
        }
        let selected = container.flatMap { c in containers.first { $0.folderName == c } } ?? containers.first
        guard let selected else {
            throw LCRemoteLaunchError(message: "no usable container for \(info.bundleIdentifier() ?? "?")")
        }

        let classicMode = info.defaultClassicMode
        let mt = classicMode == 0 ? (multitask ?? shouldLaunchInMultitask(info)) : false

        // 2) same as LCAppModel.signApp: patch + sign the app slice, then its tweak folder
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
            info.patchExecAndSignIfNeed(completionHandler: { success, error in
                if let error, !error.isEmpty, !success {
                    c.resume(throwing: LCRemoteLaunchError(message: error))
                } else {
                    c.resume()
                }
            }, progressHandler: { _ in }, forceSign: false)
        }
        // (Tweak re-signing through LCUtils.signTweaks is Swift-only and not reachable from a dylib;
        //  tweaks are signed in LiveContainer -> Tweaks or during the app-sign step above.)

        // 3) hand the selection to LiveContainer's own launch path (same defaults LCAppModel writes)
        let ud = UserDefaults.standard
        if let rel = info.relativeBundlePath { ud.set(rel, forKey: "selected") }
        if let urlStr { ud.setValue(urlStr, forKey: "launchAppUrlScheme") }
        ud.set(selected.folderName, forKey: "selectedContainer")

        if mt, #available(iOS 16.0, *) {
            try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
                LCUtils.launchMultitaskGuestApp(info.displayName() ?? "?") { _, error in
                    if let error {
                        c.resume(throwing: error)
                    } else {
                        c.resume()
                    }
                }
            }
        } else {
            let ok = LCSharedUtils.launchToGuestApp(withClassicMode: UInt(classicMode))
            if !ok {
                throw LCRemoteLaunchError(message: "launchToGuestApp failed for \(info.bundleIdentifier() ?? "?")")
            }
        }
        info.lastLaunched = Date()
        info.save()
    }
}

// MARK: - Add-On entry point (called from LCRemoteAddOnMain.m constructor)

@objc(LCRemoteAddOnEntry)
final class LCRemoteAddOnEntry: NSObject {
    @MainActor
    @objc static func start() {
        // Settings → Add-Ons → <this dylib> → opens this page (registered before the user can navigate there)
        LCUITweakHelper.registerSettingsPage {
            UIHostingController(rootView: LCRemoteSettingsView())
        }
        LCRemoteControl.shared.installLifecycleHooks()
        LCRemoteControl.shared.startIfEnabled()
    }
}
