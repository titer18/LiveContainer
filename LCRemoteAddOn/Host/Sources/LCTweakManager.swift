//
//  LCTweakManager.swift
//  LiveContainerSwiftUI
//
//  Tweak directory management: list / import / enable-disable / delete / re-sign.
//  Consistent with what LCTweaksView does:
//   - root is LCRemotePaths.tweakPath; subdirectories are per-app tweak folders
//   - disabled means a ".disabled" suffix on the file name (TweakLoader only loads unsuffixed files)
//   - after import an rpath is added like the UI does (LCParseMachO + LCPatchAddRPath)
//   - the real ZSign pass happens in LCUtils.signTweaks before launch; this can pre-sign on demand
//

import Foundation
import CryptoKit

enum LCTweakManagerError: LocalizedError {
    case badFolder(String)
    case notFound(String)
    case unsupported(String)

    var errorDescription: String? {
        switch self {
        case .badFolder(let f): return "invalid tweak folder: \(f)"
        case .notFound(let n): return "not found: \(n)"
        case .unsupported(let n): return "unsupported file type: \(n)"
        }
    }
}

struct LCTweakSignatureInfo {
    var hasSignature = false
    var sigSize = 0
    var cdhash = ""

    var json: [String: Any] { ["hasSignature": hasSignature, "sigSize": sigSize, "cdhash": cdhash] }
}

struct LCTweakSummary {
    let name: String          // display name without the .disabled suffix
    let fileName: String      // actual file name on disk
    let folder: String        // "" = root folder
    let path: String
    let isEnabled: Bool
    let isFolder: Bool
    let isFramework: Bool
    let isTweak: Bool
    var signature: LCTweakSignatureInfo?

    var json: [String: Any] {
        ["name": name, "fileName": fileName, "folder": folder, "path": path,
         "enabled": isEnabled, "isFolder": isFolder,
         "isFramework": isFramework, "isTweak": isTweak,
         "signature": signature?.json ?? [:]]
    }
}

@MainActor
enum LCTweakManager {
    static let disabledSuffix = ".disabled"

    // MARK: - Paths

    static func folderURL(_ folder: String?) throws -> URL {
        let root = LCRemotePaths.tweakPath
        guard let folder, !folder.isEmpty else { return root }
        // Reject directory traversal
        guard !folder.contains("/"), !folder.contains(".."), folder != "." else {
            throw LCTweakManagerError.badFolder(folder)
        }
        let url = root.appendingPathComponent(folder)
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue else {
            throw LCTweakManagerError.notFound(folder)
        }
        return url
    }

    static func createFolder(_ name: String) throws -> String {
        guard !name.isEmpty, !name.contains("/"), !name.contains("..") else {
            throw LCTweakManagerError.badFolder(name)
        }
        let url = LCRemotePaths.tweakPath.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        LCRemoteLogStore.shared.append("tweak folder created: \(name)", src: "api")
        return name
    }

    // MARK: - Listing

    static func list(folder: String?) throws -> [LCTweakSummary] {
        let base = try folderURL(folder)
        let fm = FileManager.default
        let names = (try? fm.contentsOfDirectory(atPath: base.path)) ?? []
        var out: [LCTweakSummary] = []
        for fileName in names.sorted() {
            let url = base.appendingPathComponent(fileName)
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: url.path, isDirectory: &isDir) else { continue }
            let enabled = !fileName.hasSuffix(disabledSuffix)
            let displayName = enabled ? fileName : String(fileName.dropLast(disabledSuffix.count))
            let isFramework = isDir.boolValue && displayName.hasSuffix(".framework")
            let isTweak = !isDir.boolValue && displayName.hasSuffix(".dylib")
            var sig: LCTweakSignatureInfo?
            if isTweak || isFramework {
                let binary = isFramework
                    ? url.appendingPathComponent((displayName as NSString).deletingPathExtension)
                    : url
                sig = signatureInfo(of: binary)
            }
            out.append(LCTweakSummary(name: displayName, fileName: fileName,
                                      folder: folder ?? "", path: url.path,
                                      isEnabled: enabled, isFolder: isDir.boolValue,
                                      isFramework: isFramework, isTweak: isTweak,
                                      signature: sig))
        }
        return out
    }

    // MARK: - Import

    private static func isZipFile(_ url: URL) -> Bool {
        guard let fh = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? fh.close() }
        return (try? fh.read(upToCount: 4)) == Data([0x50, 0x4B, 0x03, 0x04])
    }

    /// Moves the uploaded file into the tweak folder.
    /// A `.zip` (or a zip body uploaded with filename `*.framework`) is unpacked to a temp dir and its
    /// inner `.dylib` / `.framework` is installed under its OWN name (e.g. `Foo.framework`, not `Foo.zip`;
    /// the original branch kept the .zip name, so TweakLoader/list() never recognised the result).
    @discardableResult
    static func importTweak(from source: URL, folder: String?, filename: String? = nil,
                            sign: Bool = true) async throws -> LCTweakSummary {
        let base = try folderURL(folder)
        let fm = FileManager.default
        var name = filename ?? source.lastPathComponent
        guard name.hasSuffix(".dylib") || name.hasSuffix(".framework") || name.hasSuffix(".zip") else {
            throw LCTweakManagerError.unsupported(name)
        }

        let zippedBody = name.hasSuffix(".zip") || (name.hasSuffix(".framework") && isZipFile(source))
        if zippedBody {
            let tmp = fm.temporaryDirectory.appendingPathComponent("lc-tweak-\(UUID().uuidString)")
            try fm.createDirectory(at: tmp, withIntermediateDirectories: true)
            let rc = extract(source.path, tmp.path, Progress(totalUnitCount: 1))
            guard rc == 0 else {
                try? fm.removeItem(at: tmp)
                throw LCTweakManagerError.unsupported("zip extraction failed: \(name)")
            }
            let inner = (try? fm.contentsOfDirectory(atPath: tmp.path)) ?? []
            guard let innerName = inner.first(where: { $0.hasSuffix(".framework") || $0.hasSuffix(".dylib") }) else {
                try? fm.removeItem(at: tmp)
                throw LCTweakManagerError.unsupported("no .dylib / .framework inside the zip")
            }
            let dest = base.appendingPathComponent(innerName)
            if fm.fileExists(atPath: dest.path) { try fm.removeItem(at: dest) }
            try fm.moveItem(at: tmp.appendingPathComponent(innerName), to: dest)
            try? fm.removeItem(at: tmp)
            name = innerName
        } else {
            let dest = base.appendingPathComponent(name)
            if fm.fileExists(atPath: dest.path) { try fm.removeItem(at: dest) }
            if source.path != dest.path {
                try fm.moveItem(at: source, to: dest)
            }
        }

        // NOTE: the Add-On build does not patch the @executable_path/Frameworks rpath (LCParseMachO
        // is internal to the app module). Tweaks imported through the LiveContainer UI keep that step.

        // NOTE: signing uploaded tweaks is done in LiveContainer -> Tweaks (not available to the dylib).

        LCRemoteLogStore.shared.append("tweak imported: \(name) into \(folder ?? "<root>")", src: "api")
        let summaries = try list(folder: folder)
        return summaries.first { $0.fileName == name || $0.name == name }
            ?? LCTweakSummary(name: name, fileName: name, folder: folder ?? "", path: base.appendingPathComponent(name).path,
                              isEnabled: true, isFolder: name.hasSuffix(".framework"),
                              isFramework: name.hasSuffix(".framework"),
                              isTweak: name.hasSuffix(".dylib"))
    }

    // MARK: - Enable, disable, delete

    /// Callers may pass the display name (no .disabled) or the on-disk name; both resolve here
    private static func resolve(_ base: URL, name: String) throws -> (displayName: String, url: URL) {
        let fm = FileManager.default
        let stripped = name.hasSuffix(disabledSuffix) ? String(name.dropLast(disabledSuffix.count)) : name
        var candidates = [name, stripped, stripped + disabledSuffix]
        var seen = Set<String>()
        candidates = candidates.filter { seen.insert($0).inserted }
        for candidate in candidates {
            let url = base.appendingPathComponent(candidate)
            if fm.fileExists(atPath: url.path) {
                return (stripped, url)
            }
        }
        throw LCTweakManagerError.notFound(name)
    }

    static func setEnabled(folder: String?, name: String, enabled: Bool) throws -> LCTweakSummary {
        let base = try folderURL(folder)
        let fm = FileManager.default
        let (displayName, currentURL) = try resolve(base, name: name)
        var isDir: ObjCBool = false
        fm.fileExists(atPath: currentURL.path, isDirectory: &isDir)
        guard !isDir.boolValue || displayName.hasSuffix(".framework") else {
            throw LCTweakManagerError.unsupported("\(displayName) is a tweak folder; it cannot be enabled or disabled")
        }
        let targetName = enabled ? displayName : displayName + disabledSuffix
        if currentURL.lastPathComponent != targetName {
            try fm.moveItem(at: currentURL, to: base.appendingPathComponent(targetName))
        }
        LCRemoteLogStore.shared.append("tweak \(displayName) -> \(enabled ? "enabled" : "disabled")", src: "api")
        return LCTweakSummary(name: displayName, fileName: targetName, folder: folder ?? "",
                              path: base.appendingPathComponent(targetName).path,
                              isEnabled: enabled, isFolder: isDir.boolValue,
                              isFramework: displayName.hasSuffix(".framework"),
                              isTweak: displayName.hasSuffix(".dylib"))
    }

    static func delete(folder: String?, name: String) throws {
        let base = try folderURL(folder)
        let (displayName, url) = try resolve(base, name: name)
        try FileManager.default.removeItem(at: url)
        LCRemoteLogStore.shared.append("tweak deleted: \(name)", src: "api")
    }

    // MARK: - Signature inspection

    /// Parses LC_CODE_SIGNATURE and the CodeDirectory and computes the cdhash (first 8 bytes of sha256).
    /// Only the header and the signature blob are read, so multi-MB dylibs stay fast.
    static func signatureInfo(of url: URL) -> LCTweakSignatureInfo {
        var info = LCTweakSignatureInfo()
        guard let fh = try? FileHandle(forReadingFrom: url) else { return info }
        defer { try? fh.close() }
        guard let head = try? fh.read(upToCount: 32), head.count == 32 else { return info }
        let magicLE = head.withUnsafeBytes { $0.load(as: UInt32.self) }
        guard magicLE == 0xFEEDFACF else { return info }   // Only 64-bit little-endian Mach-O
        let ncmds = head.withUnsafeBytes { $0.load(fromByteOffset: 16, as: UInt32.self) }
        guard let cmds = try? fh.read(upToCount: Int(ncmds) * 32 * 8), !cmds.isEmpty else { return info }

        var dataoff = 0, datasize = 0
        var offset = 0
        let count = Int(ncmds)
        var i = 0
        while i < count && offset + 8 <= cmds.count {
            let cmd = cmds.withUnsafeBytes { $0.load(fromByteOffset: offset, as: UInt32.self) }
            let cmdsize = cmds.withUnsafeBytes { $0.load(fromByteOffset: offset + 4, as: UInt32.self) }
            if cmd == 0x1D {   // LC_CODE_SIGNATURE
                dataoff = Int(cmds.withUnsafeBytes { $0.load(fromByteOffset: offset + 8, as: UInt32.self) })
                datasize = Int(cmds.withUnsafeBytes { $0.load(fromByteOffset: offset + 12, as: UInt32.self) })
                break
            }
            guard cmdsize >= 8 else { break }
            offset += Int(cmdsize)
            i += 1
        }
        guard dataoff > 0, datasize > 0 else { return info }

        info.hasSignature = true
        info.sigSize = datasize
        guard let fh2 = try? FileHandle(forReadingFrom: url) else { return info }
        defer { try? fh2.close() }
        try? fh2.seek(toOffset: UInt64(dataoff))
        guard let blob = try? fh2.read(upToCount: datasize), blob.count >= 20 else { return info }
        // SuperBlob: magic(4) length(4) count(4) then (type, offset) x count
        let magic = blob.withUnsafeBytes { $0.load(as: UInt32.self).bigEndian }
        guard magic == 0xFADE0CC0 else { return info }
        let n = Int(blob.withUnsafeBytes { $0.load(fromByteOffset: 8, as: UInt32.self).bigEndian })
        for idx in 0..<max(0, min(n, 16)) {
            let off = Int(blob.withUnsafeBytes { $0.load(fromByteOffset: 12 + idx * 8 + 4, as: UInt32.self).bigEndian })
            guard off + 4 <= blob.count else { continue }
            let cdMagic = blob.withUnsafeBytes { $0.load(fromByteOffset: off, as: UInt32.self).bigEndian }
            guard cdMagic == 0xFADE0C02 else { continue }   // CodeDirectory
            let cdLen = Int(blob.withUnsafeBytes { $0.load(fromByteOffset: off + 4, as: UInt32.self).bigEndian })
            guard cdLen > 0, off + cdLen <= blob.count else { continue }
            let cd = blob.subdata(in: off..<(off + cdLen))
            info.cdhash = SHA256.hash(data: cd).prefix(8).map { String(format: "%02x", $0) }.joined()
            break
        }
        return info
    }

    /// Tweak folder names shown in the UI (same scan as LiveContainerSwiftUIApp.init), excluding UIAddOns.
    static func folderNames() -> [String] {
        let fm = FileManager.default
        let names = (try? fm.contentsOfDirectory(atPath: LCRemotePaths.tweakPath.path)) ?? []
        var out: [String] = []
        for n in names {
            var isDir: ObjCBool = false
            let url = LCRemotePaths.tweakPath.appendingPathComponent(n)
            guard fm.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue else { continue }
            let folder = n.hasSuffix(disabledSuffix) ? String(n.dropLast(disabledSuffix.count)) : n
            if folder.caseInsensitiveCompare("UIAddOns") != .orderedSame { out.append(folder) }
        }
        return out.sorted()
    }

    /// Re-signs tweaks of a folder with LiveContainer's own SecuritySigner (the same engine as
    /// LCUtils.signTweaks in the app): pass 1 walks the folder and selects .dylib / .framework
    /// binaries that are invalid or when force=true; pass 2 calls SecuritySigner.sign(withFileURLs:key:pass:...)
    /// with LCUtils.certificateData and the stored cert password, then reports before/after cdhashes.
    /// With no certificate configured (password nil) this is a no-op, exactly like LCUtils.signTweaks.
    static func sign(folder: String?, force: Bool) async throws -> [String: Any] {
        let base = try folderURL(folder)
        let before = try list(folder: folder).reduce(into: [String: String]()) { acc, item in
            acc[item.fileName] = item.signature?.cdhash ?? ""
        }

        var result: [String: Any] = [
            "folder": folder ?? "",
            "force": force,
            "files": [],
            "changedCount": 0,
            "signed": false
        ]
        let pass = LCSharedUtils.certificatePassword() as String?
        guard let pass, !pass.isEmpty else {
            result["error"] = "no certificate configured: import a certificate in LiveContainer -> Settings -> Import Certificate first"
            LCRemoteLogStore.shared.append("tweak sign: no certificate configured (no-op)", src: "api")
            return result
        }

        let fm = FileManager.default
        let urls = (try? fm.contentsOfDirectory(at: base, includingPropertiesForKeys: nil)) ?? []
        var filesToSign: [URL] = []
        for var fileURL in urls {
            let attrs = try? fm.attributesOfItem(atPath: fileURL.path)
            let type = attrs?[.type] as? FileAttributeType
            let name = fileURL.lastPathComponent
            let baseName = name.hasSuffix(disabledSuffix) ? String(name.dropLast(disabledSuffix.count)) : name
            if type == .typeDirectory {
                if !baseName.hasSuffix(".framework") { continue }
                guard let fw = Bundle(url: fileURL), let exe = fw.executableURL else { continue }
                fileURL = exe
            } else if type == .typeRegular {
                if !baseName.hasSuffix(".dylib") { continue }
            } else {
                continue
            }
            if !force, LCRemoteCheckCodeSignature(fileURL.path) { continue }
            filesToSign.append(fileURL)
        }

        var signError: String?
        if !filesToSign.isEmpty {
            // Same pre-pass as LCUtils.signTweaks: fix up fat binaries that carry an arm64e slice
            // without CPU_SUBTYPE_LIB64 before handing them to SecuritySigner.
            for fileURL in filesToSign {
                LCPatchAppBundleFixupARM64eSlice(fileURL)
            }
            do {
                try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
                    _ = SecuritySigner.sign(withFileURLs: filesToSign, key: LCUtils.certificateData(), pass: pass) { success, error in
                        if success {
                            c.resume()
                        } else if let error {
                            c.resume(throwing: error)
                        } else {
                            c.resume()
                        }
                    }
                }
            } catch {
                signError = error.localizedDescription
            }
        }

        let after = try list(folder: folder)
        var files: [[String: Any]] = []
        var changed = 0
        for item in after {
            guard let sig = item.signature, sig.hasSignature else { continue }
            let prev = before[item.fileName] ?? ""
            let didChange = !prev.isEmpty && prev != sig.cdhash
            if didChange { changed += 1 }
            files.append(["name": item.fileName, "cdhash": sig.cdhash, "sigSize": sig.sigSize, "before": prev, "changed": didChange])
        }
        result["files"] = files
        result["changedCount"] = changed
        result["signed"] = changed > 0
        result["certificatePasswordPresent"] = true
        if let signError { result["error"] = signError }
        if changed == 0 && signError == nil {
            result["hint"] = #"No signature changed: either every tweak already had a valid signature (force=false skips them) or the certificate failed to load. Try {"force":true}."#
        }
        LCRemoteLogStore.shared.append("tweak sign folder=\(folder ?? "<root>") force=\(force) candidates=\(filesToSign.count) changed=\(changed)", src: "api")
        return result
    }
}
