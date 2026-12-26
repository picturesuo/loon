// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

/// Size and shape limits applied to every user-supplied extension package.
public struct ExtensionImportLimits: Sendable, Equatable {
    /// Largest accepted ZIP file on disk.
    public var maxArchiveBytes: Int
    /// Largest total of all unpacked file sizes.
    public var maxTotalBytes: Int
    /// Largest single unpacked file.
    public var maxFileBytes: Int
    /// Most files plus directories in one package.
    public var maxEntries: Int
    /// Deepest accepted path, counted in components.
    public var maxPathDepth: Int
    /// Largest accepted `manifest.json`.
    public var maxManifestBytes: Int

    public init(
        maxArchiveBytes: Int = 128 << 20,
        maxTotalBytes: Int = 256 << 20,
        maxFileBytes: Int = 64 << 20,
        maxEntries: Int = 20_000,
        maxPathDepth: Int = 24,
        maxManifestBytes: Int = 1 << 20
    ) {
        self.maxArchiveBytes = maxArchiveBytes
        self.maxTotalBytes = maxTotalBytes
        self.maxFileBytes = maxFileBytes
        self.maxEntries = maxEntries
        self.maxPathDepth = maxPathDepth
        self.maxManifestBytes = maxManifestBytes
    }

    public static let `default` = ExtensionImportLimits()
}

/// Why a user-supplied package was refused. Nothing is installed when any of these is thrown.
public enum ExtensionImportError: Error, Equatable, Sendable, LocalizedError {
    case sourceNotFound
    case unsupportedSourceFormat
    /// CRX packages carry a signature that this host does not verify, so they are refused rather than silently unwrapped.
    case crxNotSupported
    case archiveTooLarge
    case tooManyEntries
    case totalSizeTooLarge
    case fileTooLarge(String)
    case pathTooDeep(String)
    case unsafePath(String)
    case duplicatePath(String)
    case unsupportedEntryType(String)
    case nativeExecutable(String)
    case malformedArchive(String)
    case unsupportedArchiveFeature(String)
    case missingManifest
    case invalidManifest(String)

    public var errorDescription: String? {
        switch self {
        case .sourceNotFound: "The extension file or folder does not exist."
        case .unsupportedSourceFormat: "Choose an unpacked extension folder or a .zip archive."
        case .crxNotSupported: "CRX packages are not supported. Unpack the extension and choose its folder."
        case .archiveTooLarge: "The archive is larger than the allowed limit."
        case .tooManyEntries: "The package contains too many files."
        case .totalSizeTooLarge: "The unpacked package is larger than the allowed limit."
        case .fileTooLarge(let path): "\(path) is larger than the allowed limit."
        case .pathTooDeep(let path): "\(path) is nested too deeply."
        case .unsafePath(let path): "\(path) is not a safe relative path."
        case .duplicatePath(let path): "\(path) appears more than once (paths are compared without case)."
        case .unsupportedEntryType(let path): "\(path) is a link or special file, which packages may not contain."
        case .nativeExecutable(let path): "\(path) is a native executable, which packages may not contain."
        case .malformedArchive(let detail): "The archive is damaged: \(detail)."
        case .unsupportedArchiveFeature(let detail): "The archive uses an unsupported feature: \(detail)."
        case .missingManifest: "No manifest.json was found at the top of the package."
        case .invalidManifest(let detail): "manifest.json is invalid: \(detail)."
        }
    }
}

/// Copies an unpacked folder or ZIP archive into a host-owned directory after validating every entry.
///
/// The copy contains only regular files and directories, written fresh with
/// non-executable permissions and without extended attributes from the source.
/// The caller's original is never modified or executed.
enum ExtensionPackageImporter {
    enum SourceKind: String, Codable, Sendable {
        case directory
        case zipArchive
    }

    struct Result: Sendable {
        var kind: SourceKind
        var name: String
        var fileCount: Int
        var totalBytes: Int
    }

    private enum EntryKind { case file, directory }

    private struct PendingEntry {
        var path: String
        var kind: EntryKind
        var declaredSize: Int
        var read: (Int) throws -> Data
    }

    static func importPackage(from source: URL, into destination: URL, limits: ExtensionImportLimits) throws -> Result {
        let source = source.standardizedFileURL
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: source.path, isDirectory: &isDirectory) else {
            throw ExtensionImportError.sourceNotFound
        }

        let kind: SourceKind
        let entries: [PendingEntry]
        if isDirectory.boolValue {
            kind = .directory
            entries = try directoryEntries(source.resolvingSymlinksInPath(), limits: limits)
        } else {
            kind = .zipArchive
            entries = try archiveEntries(source, limits: limits)
        }

        let (root, accepted) = try selectPackageRoot(entries, limits: limits)
        let declaredTotal = accepted.reduce(0) { $0 + $1.declaredSize }
        guard declaredTotal <= limits.maxTotalBytes else { throw ExtensionImportError.totalSizeTooLarge }

        let fileManager = FileManager.default
        try fileManager.createDirectory(at: destination, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o755])
        var written = 0
        var files = 0
        do {
            for entry in accepted {
                let relative = String(entry.path.dropFirst(root.count))
                let target = destination.appending(path: relative, directoryHint: entry.kind == .directory ? .isDirectory : .notDirectory)
                switch entry.kind {
                case .directory:
                    try fileManager.createDirectory(at: target, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o755])
                case .file:
                    let bytes = try entry.read(limits.maxFileBytes)
                    written += bytes.count
                    guard written <= limits.maxTotalBytes else { throw ExtensionImportError.totalSizeTooLarge }
                    if isNativeExecutable(bytes) { throw ExtensionImportError.nativeExecutable(relative) }
                    try fileManager.createDirectory(
                        at: target.deletingLastPathComponent(),
                        withIntermediateDirectories: true,
                        attributes: [.posixPermissions: 0o755]
                    )
                    try bytes.write(to: target, options: .withoutOverwriting)
                    try fileManager.setAttributes([.posixPermissions: 0o644], ofItemAtPath: target.path)
                    files += 1
                }
            }
            let manifest = try readManifest(destination.appending(path: "manifest.json"), limits: limits)
            return Result(kind: kind, name: manifest["name"] as? String ?? "", fileCount: files, totalBytes: written)
        } catch {
            try? fileManager.removeItem(at: destination)
            throw error
        }
    }

    // MARK: - Sources

    private static func directoryEntries(_ root: URL, limits: ExtensionImportLimits) throws -> [PendingEntry] {
        var entries: [PendingEntry] = []
        try walk(root, relative: [], limits: limits, into: &entries)
        return entries
    }

    /// Walks without following links. Relative paths are built from names, never from resolved paths.
    private static func walk(_ directory: URL, relative: [String], limits: ExtensionImportLimits, into entries: inout [PendingEntry]) throws {
        let keys: [URLResourceKey] = [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]
        let children = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: keys, options: [])
        for url in children.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            let components = relative + [url.lastPathComponent]
            let path = components.joined(separator: "/")
            guard entries.count < limits.maxEntries else { throw ExtensionImportError.tooManyEntries }
            guard components.count <= limits.maxPathDepth else { throw ExtensionImportError.pathTooDeep(path) }
            let values = try url.resourceValues(forKeys: Set(keys))
            if values.isSymbolicLink == true { throw ExtensionImportError.unsupportedEntryType(path) }
            if values.isDirectory == true {
                entries.append(PendingEntry(path: path, kind: .directory, declaredSize: 0, read: { _ in Data() }))
                try walk(url, relative: components, limits: limits, into: &entries)
            } else if values.isRegularFile == true {
                let size = values.fileSize ?? 0
                if size > limits.maxFileBytes { throw ExtensionImportError.fileTooLarge(path) }
                entries.append(PendingEntry(path: path, kind: .file, declaredSize: size, read: { limit in
                    let data = try Data(contentsOf: url, options: .mappedIfSafe)
                    guard data.count <= limit else { throw ExtensionImportError.fileTooLarge(path) }
                    return data
                }))
            } else {
                throw ExtensionImportError.unsupportedEntryType(path)
            }
        }
    }

    private static func archiveEntries(_ source: URL, limits: ExtensionImportLimits) throws -> [PendingEntry] {
        let size = (try source.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        guard size <= limits.maxArchiveBytes else { throw ExtensionImportError.archiveTooLarge }
        let data = try Data(contentsOf: source, options: .mappedIfSafe)
        guard data.count >= 4 else { throw ExtensionImportError.unsupportedSourceFormat }
        switch data.readUInt32(at: 0) {
        case 0x3432_7243: // "Cr24"
            throw ExtensionImportError.crxNotSupported
        case 0x0403_4b50, 0x0605_4b50: // local file header, or an empty archive
            break
        default:
            throw ExtensionImportError.unsupportedSourceFormat
        }
        let reader = try ZipReader(data: data, maxEntries: limits.maxEntries)
        return reader.entries.map { entry in
            PendingEntry(
                path: entry.path,
                kind: entry.isDirectory ? .directory : .file,
                declaredSize: entry.uncompressedSize,
                read: { limit in try reader.contents(of: entry, limit: limit) }
            )
        }
    }

    // MARK: - Validation

    /// Validates every path and picks the folder that holds `manifest.json`:
    /// the package top, or a single wrapping folder as many archives use.
    private static func selectPackageRoot(_ entries: [PendingEntry], limits: ExtensionImportLimits) throws -> (String, [PendingEntry]) {
        var accepted: [PendingEntry] = []
        var seen: Set<String> = []
        for entry in entries {
            let components = try validatedComponents(entry.path, limits: limits)
            if isPlatformJunk(components) { continue }
            let key = components.joined(separator: "/").precomposedStringWithCanonicalMapping.lowercased()
            guard seen.insert(key).inserted else {
                if entry.kind == .directory { continue }
                throw ExtensionImportError.duplicatePath(entry.path)
            }
            var normalized = entry
            normalized.path = components.joined(separator: "/")
            accepted.append(normalized)
        }

        let manifestPaths = Set(accepted.filter { $0.kind == .file }.map(\.path))
        if manifestPaths.contains("manifest.json") { return ("", accepted.filter { !$0.path.isEmpty }) }

        let tops = Set(accepted.map { $0.path.split(separator: "/").first.map(String.init) ?? "" })
        if tops.count == 1, let top = tops.first, manifestPaths.contains("\(top)/manifest.json") {
            let prefix = top + "/"
            return (prefix, accepted.filter { $0.path.hasPrefix(prefix) })
        }
        throw ExtensionImportError.missingManifest
    }

    private static func validatedComponents(_ path: String, limits: ExtensionImportLimits) throws -> [String] {
        guard !path.isEmpty, !path.hasPrefix("/"), !path.contains("\\"), !path.contains("\0") else {
            throw ExtensionImportError.unsafePath(path)
        }
        let components = path.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard components.count <= limits.maxPathDepth else { throw ExtensionImportError.pathTooDeep(path) }
        for component in components {
            let hasControl = component.unicodeScalars.contains { $0.value < 0x20 || $0.value == 0x7F }
            guard !component.isEmpty, component != ".", component != "..", !hasControl, component.utf8.count <= 255 else {
                throw ExtensionImportError.unsafePath(path)
            }
        }
        return components
    }

    private static func isPlatformJunk(_ components: [String]) -> Bool {
        components.first == "__MACOSX" || components.last == ".DS_Store"
    }

    private static func isNativeExecutable(_ data: Data) -> Bool {
        guard let magic = data.readUInt32(at: 0) else { return false }
        // Mach-O thin (32/64-bit, either byte order) and universal binaries.
        return [0xFEED_FACE, 0xFEED_FACF, 0xCEFA_EDFE, 0xCFFA_EDFE, 0xCAFE_BABE, 0xBEBA_FECA].contains(magic)
    }

    private static func readManifest(_ url: URL, limits: ExtensionImportLimits) throws -> [String: Any] {
        let data = try Data(contentsOf: url)
        guard data.count <= limits.maxManifestBytes else { throw ExtensionImportError.invalidManifest("too large") }
        let object: Any
        do {
            object = try JSONSerialization.jsonObject(with: data)
        } catch {
            throw ExtensionImportError.invalidManifest("not valid JSON")
        }
        guard let manifest = object as? [String: Any] else { throw ExtensionImportError.invalidManifest("not a JSON object") }
        // WebKit loads manifests without these and only warns, so the keys Chrome requires are enforced here.
        guard let version = manifest["manifest_version"] as? Int, [2, 3].contains(version) else {
            throw ExtensionImportError.invalidManifest("manifest_version must be 2 or 3")
        }
        for key in ["name", "version"] {
            guard let value = manifest[key] as? String, !value.trimmingCharacters(in: .whitespaces).isEmpty else {
                throw ExtensionImportError.invalidManifest("missing \(key)")
            }
        }
        return manifest
    }
}
