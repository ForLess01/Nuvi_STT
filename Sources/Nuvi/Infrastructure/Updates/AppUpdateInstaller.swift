import AppKit
import CryptoKit
import Foundation
import Security

enum AppUpdateInstallState: Equatable, Sendable {
    case idle
    case downloading(progress: Double)
    case verifying
    case installing
    case failed(String)

    var isActive: Bool {
        switch self {
        case .downloading, .verifying, .installing:
            return true
        case .idle, .failed:
            return false
        }
    }
}

enum AppUpdateInstallError: LocalizedError, Equatable {
    case installerUnavailable
    case noDownloadableAsset
    case notInstalledAsAppBundle
    case destinationNotWritable(String)
    case untrustedRedirectHost(String)
    case downloadFailed(String)
    case checksumMismatch
    case sizeMismatch
    case extractionFailed(String)
    case verificationFailed(String)
    case backupFailed(String)
    case launchHelperFailed(String)

    var errorDescription: String? {
        switch self {
        case .installerUnavailable:
            return trLocalized(
                "In-app updates are unavailable in this session. Open the release page to update manually.",
                "Las actualizaciones integradas no están disponibles en esta sesión. Abre la página de la versión para actualizar manualmente."
            )
        case .noDownloadableAsset:
            return trLocalized(
                "This release has no verified downloadable package. Open the release page to install manually.",
                "Esta versión no tiene un paquete descargable verificado. Abre la página de la versión para instalar manualmente."
            )
        case .notInstalledAsAppBundle:
            return trLocalized(
                "In-app updates require running Nuvi from an installed Nuvi.app bundle.",
                "Las actualizaciones integradas requieren ejecutar Nuvi desde un paquete Nuvi.app instalado."
            )
        case .destinationNotWritable(let folder):
            return trLocalized(
                "Nuvi cannot write to \(folder). Update manually or run brew upgrade --cask nuvi.",
                "Nuvi no tiene permiso de escritura en \(folder). Actualiza manualmente o ejecuta brew upgrade --cask nuvi."
            )
        case .untrustedRedirectHost(let host):
            return trLocalized(
                "Update download was blocked because it redirected to an untrusted host (\(host)).",
                "La descarga de la actualización se bloqueó porque redirigió a un servidor no confiable (\(host))."
            )
        case .downloadFailed(let detail):
            return trLocalized(
                "Could not download the update: \(detail)",
                "No se pudo descargar la actualización: \(detail)"
            )
        case .checksumMismatch:
            return trLocalized(
                "The downloaded update failed SHA-256 verification and was discarded.",
                "La actualización descargada falló la verificación SHA-256 y fue descartada."
            )
        case .sizeMismatch:
            return trLocalized(
                "The downloaded archive size did not match the published release and was discarded.",
                "El tamaño del archivo descargado no coincide con la versión publicada y fue descartado."
            )
        case .extractionFailed(let detail):
            return trLocalized(
                "Could not extract the update archive: \(detail)",
                "No se pudo extraer el archivo de actualización: \(detail)"
            )
        case .verificationFailed(let detail):
            return trLocalized(
                "Update verification failed: \(detail)",
                "La verificación de la actualización falló: \(detail)"
            )
        case .backupFailed(let detail):
            return trLocalized(
                "Could not create a rollback backup before updating: \(detail)",
                "No se pudo crear una copia de respaldo antes de actualizar: \(detail)"
            )
        case .launchHelperFailed(let detail):
            return trLocalized(
                "Could not launch the update installer: \(detail)",
                "No se pudo iniciar el instalador de la actualización: \(detail)"
            )
        }
    }
}

/// Cryptographic and metadata snapshot of an `.app` bundle used to enforce
/// fail-closed same-team verification before replacing the running app.
struct AppBundleInspection: Equatable, Sendable {
    let bundleIdentifier: String
    let shortVersion: String
    let teamIdentifier: String?
    /// Its certificate was issued by Apple for `teamIdentifier`. The name alone proves nothing.
    let isIssuedByApple: Bool
    let isAdHoc: Bool
    let hasHardenedRuntime: Bool
    let strictSignatureValid: Bool
    let entitlements: [String: Bool]
    let hasArm64Executable: Bool
}

enum AppUpdateVerifier {
    static let expectedBundleIdentifier = "com.nuvi.app"
    static let expectedEntitlements: [String: Bool] = [
        "com.apple.security.device.audio-input": true
    ]

    /// Pure policy gate enforcing that the downloaded candidate is strictly
    /// signed with a certificate that Apple issued for the Team ID of the running
    /// app (the certificate itself is renewed every year), carries hardened runtime and exact audio-input-only entitlements,
    /// targets arm64, and matches the expected newer version.
    static func validateCandidate(
        current: AppBundleInspection,
        candidate: AppBundleInspection,
        expectedVersion: String,
        installedVersion: String
    ) throws {
        guard candidate.strictSignatureValid else {
            throw AppUpdateInstallError.verificationFailed("Invalid code signature.")
        }
        guard !candidate.isAdHoc, !current.isAdHoc else {
            throw AppUpdateInstallError.verificationFailed("Ad-hoc signatures are not allowed for in-app updates.")
        }
        guard candidate.hasHardenedRuntime else {
            throw AppUpdateInstallError.verificationFailed("Candidate is missing hardened runtime.")
        }
        guard current.bundleIdentifier == expectedBundleIdentifier,
            candidate.bundleIdentifier == expectedBundleIdentifier
        else {
            throw AppUpdateInstallError.verificationFailed("Bundle identifier mismatch.")
        }
        guard let currentTeam = current.teamIdentifier, !currentTeam.isEmpty,
            let candidateTeam = candidate.teamIdentifier, candidateTeam == currentTeam
        else {
            throw AppUpdateInstallError.verificationFailed("Signing team does not match the installed app.")
        }
        guard candidate.isIssuedByApple else {
            throw AppUpdateInstallError.verificationFailed("The signing certificate was not issued by Apple for this team.")
        }
        guard candidate.entitlements == expectedEntitlements else {
            throw AppUpdateInstallError.verificationFailed("Candidate entitlements do not match policy.")
        }
        guard candidate.hasArm64Executable else {
            throw AppUpdateInstallError.verificationFailed("Candidate executable is not arm64.")
        }
        guard let installedSemver = StableAppVersion(installedVersion),
            let expectedSemver = StableAppVersion(expectedVersion),
            let candidateSemver = StableAppVersion(candidate.shortVersion),
            candidateSemver == expectedSemver,
            candidateSemver > installedSemver
        else {
            throw AppUpdateInstallError.verificationFailed("Candidate version \(candidate.shortVersion) does not match expected update \(expectedVersion).")
        }
    }

    /// Inspects an `.app` bundle on disk using `Security.framework` and Info.plist.
    static func inspectBundle(at appURL: URL) throws -> AppBundleInspection {
        let resourceValues = try appURL.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard resourceValues.isDirectory == true, resourceValues.isSymbolicLink != true else {
            throw AppUpdateInstallError.verificationFailed("Target is not a regular app bundle.")
        }

        let plistURL = appURL.appendingPathComponent("Contents/Info.plist")
        guard let plistData = try? Data(contentsOf: plistURL),
            let plist = try? PropertyListSerialization.propertyList(from: plistData, format: nil) as? [String: Any],
            let plistBundleID = plist["CFBundleIdentifier"] as? String,
            let shortVersion = plist["CFBundleShortVersionString"] as? String,
            let executableName = plist["CFBundleExecutable"] as? String
        else {
            throw AppUpdateInstallError.verificationFailed("Could not read Info.plist metadata.")
        }

        let executableURL = appURL.appendingPathComponent("Contents/MacOS/\(executableName)")
        let hasArm64 = isArm64MachO(at: executableURL)

        var staticCode: SecStaticCode?
        guard SecStaticCodeCreateWithPath(appURL as CFURL, [], &staticCode) == errSecSuccess,
            let code = staticCode
        else {
            throw AppUpdateInstallError.verificationFailed("Could not inspect code signature.")
        }

        let validityFlags = SecCSFlags(
            rawValue:
                UInt32(kSecCSCheckAllArchitectures)
                | UInt32(kSecCSCheckNestedCode)
                | UInt32(kSecCSStrictValidate)
        )
        let strictValid = SecStaticCodeCheckValidity(code, validityFlags, nil) == errSecSuccess

        var infoCF: CFDictionary?
        let infoFlags = SecCSFlags(rawValue: UInt32(kSecCSSigningInformation))
        guard SecCodeCopySigningInformation(code, infoFlags, &infoCF) == errSecSuccess,
            let info = infoCF as? [String: Any]
        else {
            throw AppUpdateInstallError.verificationFailed("Could not read signing information.")
        }

        let signedIdentifier = (info[kSecCodeInfoIdentifier as String] as? String) ?? ""
        let bundleIdentifier = signedIdentifier == plistBundleID ? signedIdentifier : ""
        let teamIdentifier = info[kSecCodeInfoTeamIdentifier as String] as? String
        let flagsRaw = (info[kSecCodeInfoFlags as String] as? NSNumber)?.uint32Value ?? 0
        let isAdHoc = (flagsRaw & SecCodeSignatureFlags.adhoc.rawValue) != 0
        let hasHardenedRuntime = (flagsRaw & SecCodeSignatureFlags.runtime.rawValue) != 0

        var normalizedEntitlements: [String: Bool] = [:]
        if let rawEntitlements = info[kSecCodeInfoEntitlementsDict as String] as? [String: Any] {
            for (key, value) in rawEntitlements {
                if let boolValue = value as? Bool {
                    normalizedEntitlements[key] = boolValue
                } else {
                    // Any non-boolean entitlement fails exact policy equality.
                    normalizedEntitlements[key] = false
                }
            }
        }

        return AppBundleInspection(
            bundleIdentifier: bundleIdentifier,
            shortVersion: shortVersion,
            teamIdentifier: teamIdentifier,
            isIssuedByApple: teamIdentifier.map { isIssuedByApple(code, team: $0, flags: validityFlags) } ?? false,
            isAdHoc: isAdHoc,
            hasHardenedRuntime: hasHardenedRuntime,
            strictSignatureValid: strictValid,
            entitlements: normalizedEntitlements,
            hasArm64Executable: hasArm64
        )
    }

    private static func isIssuedByApple(_ code: SecStaticCode, team: String, flags: SecCSFlags) -> Bool {
        // The team comes from the bundle, so it must not be able to change the requirement.
        guard team.count == 10, team.allSatisfy({ $0.isASCII && ($0.isUppercase || $0.isNumber) }) else { return false }
        let text = "anchor apple generic and identifier \"\(expectedBundleIdentifier)\" and certificate leaf[subject.OU] = \"\(team)\""
        var requirement: SecRequirement?
        guard SecRequirementCreateWithString(text as CFString, [], &requirement) == errSecSuccess,
            let requirement
        else { return false }
        return SecStaticCodeCheckValidity(code, flags, requirement) == errSecSuccess
    }

    /// Reads the Mach-O header directly to confirm arm64 support without spawning `file` or `lipo`.
    static func isArm64MachO(at url: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        guard let header = try? handle.read(upToCount: 4096), header.count >= 8 else { return false }

        func readUInt32LE(_ offset: Int) -> UInt32 {
            header.subdata(in: offset..<(offset + 4)).withUnsafeBytes { $0.load(as: UInt32.self).littleEndian }
        }
        func readUInt32BE(_ offset: Int) -> UInt32 {
            header.subdata(in: offset..<(offset + 4)).withUnsafeBytes { $0.load(as: UInt32.self).bigEndian }
        }

        let arm64CPUType: UInt32 = 0x0100_000C
        let magicLE = readUInt32LE(0)
        // Thin 64-bit Mach-O (little-endian)
        if magicLE == 0xFEED_FACF {
            return readUInt32LE(4) == arm64CPUType
        }
        // Universal / Fat Mach-O (big-endian)
        let magicBE = readUInt32BE(0)
        if magicBE == 0xCAFE_BABE {
            let count = Int(readUInt32BE(4))
            guard count > 0, count <= 16, header.count >= 8 + count * 20 else { return false }
            for index in 0..<count {
                let cpuType = readUInt32BE(8 + index * 20)
                if cpuType == arm64CPUType { return true }
            }
        }
        return false
    }
}

/// Downloads a GitHub release archive using native `URLSessionDownloadTask`
/// while allowing redirects ONLY to GitHub's HTTPS release CDN hosts,
/// verifying exact byte count and SHA-256 digest.
final class AppUpdateArchiveDownloader: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    static let allowedDownloadHosts: Set<String> = [
        "github.com",
        "objects.githubusercontent.com",
        "release-assets.githubusercontent.com",
        "github-releases.githubusercontent.com"
    ]

    static func isTrustedDownloadRedirect(_ url: URL) -> Bool {
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
            parts.scheme == "https",
            parts.port == nil,
            parts.user == nil,
            parts.password == nil,
            let host = parts.host?.lowercased(),
            allowedDownloadHosts.contains(host)
        else {
            return false
        }
        return true
    }

    static func sha256Hex(of fileURL: URL) throws -> (sha256: String, size: Int64) {
        let handle = try FileHandle(forReadingFrom: fileURL)
        defer { try? handle.close() }
        var hasher = SHA256()
        var total: Int64 = 0
        while let chunk = try handle.read(upToCount: 262_144), !chunk.isEmpty {
            try Task.checkCancellation()
            total += Int64(chunk.count)
            hasher.update(data: chunk)
        }
        let hex = hasher.finalize().map { String(format: "%02x", $0) }.joined()
        return (hex, total)
    }

    private let lock = NSLock()
    private var continuation: CheckedContinuation<Void, Error>?
    private var destinationURL: URL?
    private var expectedSize: Int64 = 0
    private var onProgress: (@Sendable (Double) -> Void)?
    private var rejectedHost: String?
    private var sizeExceeded = false
    private var moveError: Error?

    func download(
        asset: AppRelease.Asset,
        to destinationURL: URL,
        onProgress: @escaping @Sendable (Double) -> Void
    ) async throws {
        lock.withLock {
            self.destinationURL = destinationURL
            self.expectedSize = asset.size
            self.onProgress = onProgress
            self.rejectedHost = nil
            self.sizeExceeded = false
            self.moveError = nil
        }

        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 30
        configuration.timeoutIntervalForResource = 300
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil

        let session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }

        var request = URLRequest(url: asset.downloadURL)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("Nuvi-Update-Installer", forHTTPHeaderField: "User-Agent")

        let downloadTask = session.downloadTask(with: request)
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
                self.lock.withLock {
                    self.continuation = cont
                }
                downloadTask.resume()
            }
        } onCancel: {
            downloadTask.cancel()
        }

        try Task.checkCancellation()
        onProgress(1)

        let digest = try Self.sha256Hex(of: destinationURL)
        guard digest.size == asset.size else {
            throw AppUpdateInstallError.sizeMismatch
        }
        guard digest.sha256 == asset.sha256.lowercased() else {
            throw AppUpdateInstallError.checksumMismatch
        }
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        guard let nextURL = request.url, Self.isTrustedDownloadRedirect(nextURL) else {
            lock.withLock { rejectedHost = request.url?.host ?? "unknown" }
            completionHandler(nil)
            return
        }
        completionHandler(request)
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        let (expected, reporter) = lock.withLock { (expectedSize, onProgress) }
        if totalBytesWritten > AppRelease.maxArchiveSizeBytes || (expected > 0 && totalBytesWritten > expected) {
            lock.withLock { sizeExceeded = true }
            downloadTask.cancel()
            return
        }
        let denominator = max(expected, totalBytesExpectedToWrite)
        if denominator > 0 {
            reporter?(min(1, max(0, Double(totalBytesWritten) / Double(denominator))))
        }
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didFinishDownloadingTo location: URL
    ) {
        let destination = lock.withLock { destinationURL }
        guard let destination else { return }
        do {
            if FileManager.default.fileExists(atPath: destination.path) {
                try FileManager.default.removeItem(at: destination)
            }
            try FileManager.default.moveItem(at: location, to: destination)
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: destination.path)
        } catch {
            lock.withLock { moveError = error }
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let state = lock.withLock { () -> (CheckedContinuation<Void, Error>?, String?, Bool, Error?) in
            let cont = continuation
            continuation = nil
            return (cont, rejectedHost, sizeExceeded, moveError)
        }
        guard let cont = state.0 else { return }

        if let host = state.1 {
            cont.resume(throwing: AppUpdateInstallError.untrustedRedirectHost(host))
            return
        }
        if state.2 {
            cont.resume(throwing: AppUpdateInstallError.sizeMismatch)
            return
        }
        if let moveErr = state.3 {
            cont.resume(throwing: AppUpdateInstallError.downloadFailed(moveErr.localizedDescription))
            return
        }
        if let error {
            let nsError = error as NSError
            if nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled {
                cont.resume(throwing: CancellationError())
            } else {
                cont.resume(throwing: AppUpdateInstallError.downloadFailed(error.localizedDescription))
            }
            return
        }
        guard let http = task.response as? HTTPURLResponse,
            (200...299).contains(http.statusCode),
            let finalURL = http.url,
            Self.isTrustedDownloadRedirect(finalURL)
        else {
            cont.resume(throwing: AppUpdateInstallError.downloadFailed("Unexpected server response."))
            return
        }
        cont.resume()
    }
}

/// Orchestrates in-app self-updates with strict fail-closed verification,
/// rollback backup creation, and a detached atomic swap-and-relaunch helper.
struct AppUpdateInstaller: Sendable {
    typealias DownloadOperation =
        @Sendable (
            _ asset: AppRelease.Asset,
            _ destination: URL,
            _ onProgress: @escaping @Sendable (Double) -> Void
        ) async throws -> Void
    typealias ExtractOperation = @Sendable (_ archive: URL, _ destinationDir: URL) throws -> Void
    typealias CopyOperation = @Sendable (_ source: URL, _ destination: URL) throws -> Void
    typealias InspectOperation = @Sendable (_ appURL: URL) throws -> AppBundleInspection
    typealias SpawnHelperOperation =
        @Sendable (
            _ currentPID: Int32,
            _ targetApp: URL,
            _ stagedApp: URL,
            _ stageDir: URL,
            _ rollbackApp: URL
        ) throws -> Void
    typealias TerminateOperation = @MainActor @Sendable () -> Void

    let currentAppURL: @Sendable () -> URL
    let backupRootURL: @Sendable () -> URL
    let downloadArchive: DownloadOperation
    let extractArchive: ExtractOperation
    let copyBundle: CopyOperation
    let inspectBundle: InspectOperation
    let spawnHelper: SpawnHelperOperation
    let terminateApp: TerminateOperation
    let currentPID: @Sendable () -> Int32

    static func live() -> AppUpdateInstaller {
        AppUpdateInstaller(
            currentAppURL: { Bundle.main.bundleURL },
            backupRootURL: {
                let appSupport =
                    FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                    ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support", isDirectory: true)
                return appSupport.appendingPathComponent("Nuvi/Install Backups", isDirectory: true)
            },
            downloadArchive: { asset, destination, onProgress in
                let downloader = AppUpdateArchiveDownloader()
                try await downloader.download(asset: asset, to: destination, onProgress: onProgress)
            },
            extractArchive: { archive, destinationDir in
                try runDitto(arguments: ["-x", "-k", archive.path, destinationDir.path], failure: AppUpdateInstallError.extractionFailed)
            },
            copyBundle: { source, destination in
                try runDitto(arguments: ["--rsrc", "--extattr", "--acl", source.path, destination.path], failure: AppUpdateInstallError.backupFailed)
            },
            inspectBundle: { appURL in
                try AppUpdateVerifier.inspectBundle(at: appURL)
            },
            spawnHelper: { pid, targetApp, stagedApp, stageDir, rollbackApp in
                try spawnDetachedSwapHelper(
                    currentPID: pid,
                    targetApp: targetApp,
                    stagedApp: stagedApp,
                    stageDir: stageDir,
                    rollbackApp: rollbackApp
                )
            },
            terminateApp: {
                NSApp.terminate(nil)
            },
            currentPID: {
                ProcessInfo.processInfo.processIdentifier
            }
        )
    }

    func install(
        release: AppRelease,
        installedVersion: String,
        onStateChange: @escaping @MainActor @Sendable (AppUpdateInstallState) -> Void
    ) async throws {
        guard let asset = AppRelease.validatedAsset(tag: release.tag, asset: release.asset) else {
            throw AppUpdateInstallError.noDownloadableAsset
        }

        let targetApp = currentAppURL().standardizedFileURL
        guard targetApp.pathExtension == "app" else {
            throw AppUpdateInstallError.notInstalledAsAppBundle
        }
        let targetValues = try? targetApp.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard targetValues?.isDirectory == true, targetValues?.isSymbolicLink != true else {
            throw AppUpdateInstallError.notInstalledAsAppBundle
        }
        let parentDir = targetApp.deletingLastPathComponent()
        guard FileManager.default.isWritableFile(atPath: parentDir.path) else {
            throw AppUpdateInstallError.destinationNotWritable(parentDir.path)
        }

        let workRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("Nuvi-Update-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: workRoot, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: workRoot) }

        let archiveURL = workRoot.appendingPathComponent("Nuvi.zip")
        let extractDir = workRoot.appendingPathComponent("Extracted", isDirectory: true)
        try FileManager.default.createDirectory(at: extractDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])

        await onStateChange(.downloading(progress: 0))
        try await downloadArchive(asset, archiveURL) { progress in
            Task { @MainActor in
                onStateChange(.downloading(progress: progress))
            }
        }
        try Task.checkCancellation()

        await onStateChange(.verifying)
        let candidateApp = extractDir.appendingPathComponent("Nuvi.app", isDirectory: true)
        try await Task.detached(priority: .userInitiated) {
            try extractArchive(archiveURL, extractDir)
            let currentInspection = try inspectBundle(targetApp)
            let candidateInspection = try inspectBundle(candidateApp)
            try AppUpdateVerifier.validateCandidate(
                current: currentInspection,
                candidate: candidateInspection,
                expectedVersion: release.version,
                installedVersion: installedVersion
            )
        }.value
        try Task.checkCancellation()

        await onStateChange(.installing)
        let token = String(UUID().uuidString.prefix(8))
        let stageDir = parentDir.appendingPathComponent(".Nuvi-selfupdate.\(token)", isDirectory: true)
        let stagedApp = stageDir.appendingPathComponent("Nuvi.app", isDirectory: true)
        let backupDir = backupRootURL().appendingPathComponent("rollback.selfupdate.\(token)", isDirectory: true)
        let rollbackApp = backupDir.appendingPathComponent("Nuvi.app", isDirectory: true)

        do {
            try await Task.detached(priority: .userInitiated) {
                try FileManager.default.createDirectory(at: stageDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
                try FileManager.default.createDirectory(at: backupDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
                // Without the mark the copy only stays longer.
                _ = setxattr(backupDir.path, Self.rollbackMark, "1", 1, 0, 0)
                // Preserve a verified rollback copy of the currently running app first.
                try copyBundle(targetApp, rollbackApp)
                // Stage the verified candidate on the destination volume for atomic rename.
                try copyBundle(candidateApp, stagedApp)
                // Re-verify the staged copy on the destination volume before spawning the swap helper.
                let currentInspection = try inspectBundle(targetApp)
                let stagedInspection = try inspectBundle(stagedApp)
                try AppUpdateVerifier.validateCandidate(
                    current: currentInspection,
                    candidate: stagedInspection,
                    expectedVersion: release.version,
                    installedVersion: installedVersion
                )
            }.value
            try Task.checkCancellation()

            try spawnHelper(currentPID(), targetApp, stagedApp, stageDir, rollbackApp)
        } catch {
            try? FileManager.default.removeItem(at: stageDir)
            throw error
        }

        Self.pruneBackups(in: backupRootURL(), keeping: backupDir)

        // Hand off clean shutdown to AppKit; the detached helper swaps and relaunches once we exit.
        await terminateApp()
    }

    /// Set on the folders that this updater and `install-verified-app.sh` make. A name proves nothing.
    private static let rollbackMark = "com.nuvi.app.rollback"

    /// Keeps the new copy and the two before it. Only touches marked folders
    /// holding nothing but one app.
    private static func pruneBackups(in root: URL, keeping newest: URL) {
        let manager = FileManager.default
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isSymbolicLinkKey, .contentModificationDateKey]
        let folders = (try? manager.contentsOfDirectory(at: root, includingPropertiesForKeys: Array(keys))) ?? []
        let backups = folders.compactMap { folder -> (url: URL, date: Date)? in
            guard folder.lastPathComponent != newest.lastPathComponent,
                folder.lastPathComponent.hasPrefix("rollback."),
                getxattr(folder.path, rollbackMark, nil, 0, 0, XATTR_NOFOLLOW) > 0,
                let values = try? folder.resourceValues(forKeys: keys),
                values.isDirectory == true, values.isSymbolicLink != true,
                (try? manager.contentsOfDirectory(atPath: folder.path)) == ["Nuvi.app"]
            else { return nil }
            return (folder, values.contentModificationDate ?? .distantFuture)
        }
        for backup in backups.sorted(by: { $0.date > $1.date }).dropFirst(2) {
            do { try manager.removeItem(at: backup.url) } catch {
                NuviLog.write("Nuvi/update: an old rollback was not removed: \(error.localizedDescription)")
            }
        }
    }

    private static func runDitto(
        arguments: [String],
        failure: (String) -> AppUpdateInstallError
    ) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        process.arguments = arguments
        let stderrPipe = Pipe()
        process.standardError = stderrPipe
        process.standardOutput = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            throw failure(error.localizedDescription)
        }
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            let errData = stderrPipe.fileHandleForReading.readDataToEndOfFile()
            let errText = String(data: errData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            throw failure(errText.isEmpty ? "ditto exited with status \(process.terminationStatus)" : errText)
        }
    }

    /// Spawns a detached POSIX shell script passing all paths as argv parameters
    /// (never interpolated into script text) so the app can exit cleanly before
    /// the bundle is atomically swapped and relaunched.
    static func spawnDetachedSwapHelper(
        currentPID: Int32,
        targetApp: URL,
        stagedApp: URL,
        stageDir: URL,
        rollbackApp: URL
    ) throws {
        let script = """
            set -eu
            OLD_PID="$1"
            TARGET_APP="$2"
            STAGED_APP="$3"
            STAGE_DIR="$4"
            ROLLBACK_APP="$5"
            PREVIOUS_APP="$STAGE_DIR/previous-Nuvi.app"

            i=0
            while kill -0 "$OLD_PID" 2>/dev/null; do
              i=$((i + 1))
              if [ "$i" -ge 150 ]; then
                rm -rf "$STAGE_DIR"
                exit 1
              fi
              sleep 0.1
            done

            mv "$TARGET_APP" "$PREVIOUS_APP"
            if ! mv "$STAGED_APP" "$TARGET_APP"; then
              mv "$PREVIOUS_APP" "$TARGET_APP" 2>/dev/null || true
              exit 1
            fi

            rm -rf "$STAGE_DIR"
            /usr/bin/open -n "$TARGET_APP" >/dev/null 2>&1 || /usr/bin/open "$TARGET_APP" >/dev/null 2>&1 || true
            """

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = [
            "-c",
            script,
            "nuvi-self-updater",
            String(currentPID),
            targetApp.path,
            stagedApp.path,
            stageDir.path,
            rollbackApp.path
        ]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            throw AppUpdateInstallError.launchHelperFailed(error.localizedDescription)
        }
    }
}
