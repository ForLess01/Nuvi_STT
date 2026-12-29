import XCTest
@testable import Nuvi

@MainActor
final class AppUpdateServiceTests: XCTestCase {
    private var defaults: UserDefaults!
    private var suite: String!
    private var now = Date(timeIntervalSince1970: 1_800_000_000)

    override func setUp() async throws {
        suite = "AppUpdateServiceTests.\(UUID())"
        defaults = UserDefaults(suiteName: suite)!
    }

    override func tearDown() async throws {
        defaults.removePersistentDomain(forName: suite)
    }

    private func response(
        _ tag: String = "v2.2.1", status: Int = 200,
        url: String? = nil, draft: Bool = false, prerelease: Bool = false,
        retryAfter: String? = nil
    ) throws -> AppUpdateResponse {
        let data = try JSONSerialization.data(withJSONObject: [
            "tag_name": tag, "html_url": url ?? "https://github.com/ForLess01/Nuvi_STT/releases/tag/\(tag)",
            "draft": draft, "prerelease": prerelease
        ])
        return AppUpdateResponse(data: data, status: status, retryAfter: retryAfter)
    }

    private func service(
        fetch: @escaping AppUpdateService.Fetch,
        notify: @escaping AppUpdateService.Notify = { _ in .delivered },
        installed: String = "2.2.0"
    ) -> AppUpdateService {
        AppUpdateService(
            installedVersion: installed, defaults: defaults,
            now: { self.now }, fetch: fetch, notify: notify)
    }

    func testNumericStableVersions() {
        XCTAssertTrue(StableAppVersion("2.10.0")! > StableAppVersion("v2.9.9")!)
        XCTAssertEqual(StableAppVersion("v2.2.1"), StableAppVersion("2.2.1"))
        for invalid in ["2.2", "2.2.1-rc.1", "2.2.1+build", "-1.2.3", "2.2.1/evil", "2.2.9999999999999999999999"] {
            XCTAssertNil(StableAppVersion(invalid))
        }
    }

    func testFindsUpdateAndDeduplicatesAfterRestart() async throws {
        var notices = 0
        let reply = try response()
        let app = service(
            fetch: { reply },
            notify: { _ in
                notices += 1; return .delivered
            })
        await app.check()
        XCTAssertEqual(app.availableRelease?.version, "2.2.1")
        XCTAssertEqual(notices, 1)
        let restarted = service(
            fetch: { reply },
            notify: { _ in
                notices += 1; return .delivered
            })
        XCTAssertEqual(restarted.availableRelease?.version, "2.2.1")
        await restarted.check(force: true)
        XCTAssertEqual(notices, 1)
    }

    func testEqualOlderAndInvalidInstalledDoNotNotify() async throws {
        var notices = 0
        for installed in ["2.2.1", "2.10.0", "unknown"] {
            let app = service(
                fetch: { try self.response() },
                notify: { _ in
                    notices += 1; return .delivered
                }, installed: installed)
            await app.check(force: true)
            XCTAssertNil(app.availableRelease)
        }
        XCTAssertEqual(notices, 0)
    }

    func testRejectsUntrustedURLsAndUnstableReleases() async throws {
        let unsafe = [
            "http://github.com/ForLess01/Nuvi_STT/releases/tag/v2.2.1",
            "https://github.com.evil.test/ForLess01/Nuvi_STT/releases/tag/v2.2.1",
            "https://user@github.com/ForLess01/Nuvi_STT/releases/tag/v2.2.1",
            "https://github.com/other/repo/releases/tag/v2.2.1",
            "https://github.com/ForLess01/Nuvi_STT/releases/tag/v2.2.1#evil",
            "https://github.com/ForLess01/Nuvi_STT/releases/tag/v2.2.1?evil=1",
            "https://github.com:443/ForLess01/Nuvi_STT/releases/tag/v2.2.1",
            "https://github.com/ForLess01/Nuvi_STT/releases/tag/v9.0.0"
        ]
        for url in unsafe {
            let app = service(fetch: { try self.response(url: url) })
            await app.check(force: true)
            XCTAssertNil(app.availableRelease, url)
            XCTAssertEqual(app.status, .failed)
        }
        for reply in [try response(draft: true), try response(prerelease: true), try response("v2.3.0-beta")] {
            let app = service(fetch: { reply })
            await app.check(force: true)
            XCTAssertNil(app.availableRelease)
        }
    }

    func testAutomaticThrottleSurvivesRestartAndManualCheckRefreshes() async throws {
        var requests = 0
        let reply = try response()
        let fetch: AppUpdateService.Fetch = {
            requests += 1; return reply
        }
        await service(fetch: fetch).check()
        let restarted = service(fetch: fetch)
        await restarted.check()
        XCTAssertEqual(requests, 1)
        await restarted.check(force: true)
        XCTAssertEqual(requests, 2)
        now += 12 * 60 * 60
        await restarted.check()
        XCTAssertEqual(requests, 3)
    }

    func testOfflineKeepsAvailableReleaseAndNotificationFailureRetries() async throws {
        var attempts = 0
        let reply = try response()
        let app = service(
            fetch: { reply },
            notify: { _ in
                attempts += 1; return .failed
            })
        await app.check()
        XCTAssertEqual(app.notificationStatus, .failed)
        await app.check(force: true)
        XCTAssertEqual(attempts, 2)
        let offline = service(fetch: { throw URLError(.notConnectedToInternet) })
        await offline.check(force: true)
        XCTAssertEqual(offline.status, .failed)
        XCTAssertEqual(offline.availableRelease?.version, "2.2.1")
    }

    func testPermissionDenialNeverHidesUpdateOrMarksDelivered() async throws {
        let reply = try response()
        let denied = service(fetch: { reply }, notify: { _ in .denied })
        await denied.check()
        XCTAssertEqual(denied.availableRelease?.version, "2.2.1")
        XCTAssertEqual(denied.notificationStatus, .denied)
        var delivered = 0
        let granted = service(
            fetch: { reply },
            notify: { _ in
                delivered += 1; return .delivered
            })
        await granted.check(force: true)
        XCTAssertEqual(delivered, 1)
    }

    func testRateLimitBackoffAppliesEvenToManualChecksAndPersists() async throws {
        var requests = 0
        let reply = try response(status: 429, retryAfter: "7200")
        let fetch: AppUpdateService.Fetch = {
            requests += 1; return reply
        }
        await service(fetch: fetch).check()
        let restarted = service(fetch: fetch)
        await restarted.check(force: true)
        XCTAssertEqual(requests, 1)
        XCTAssertEqual(restarted.status, .rateLimited)
        now += 7201
        await restarted.check(force: true)
        XCTAssertEqual(requests, 2)
    }

    func testOverlapIsSingleFlightAndStopIgnoresLateResponse() async throws {
        var requests = 0
        var continuation: CheckedContinuation<AppUpdateResponse, Error>?
        let app = service(fetch: {
            requests += 1
            return try await withCheckedThrowingContinuation { continuation = $0 }
        })
        let first = Task { await app.check() }
        while continuation == nil { await Task.yield() }
        let overlap = Task { await app.check(force: true) }
        await Task.yield()
        XCTAssertEqual(requests, 1)
        app.stop()
        continuation?.resume(returning: try response())
        await first.value
        await overlap.value
        XCTAssertNil(app.availableRelease)
        XCTAssertFalse(app.isChecking)
    }

    func testNewerReleaseNotifiesAgainAndOlderResponseKeepsKnownUpdate() async throws {
        var reply = try response()
        var versions: [String] = []
        let app = service(
            fetch: { reply },
            notify: {
                versions.append($0.version); return .delivered
            })
        await app.check()
        reply = try response("v2.3.0")
        await app.check(force: true)
        XCTAssertEqual(versions, ["2.2.1", "2.3.0"])
        reply = try response()
        await app.check(force: true)
        XCTAssertEqual(app.availableRelease?.version, "2.3.0")
        XCTAssertEqual(versions.count, 2)
    }

    func testMalformedPayloadAndHTTPFailuresRetainKnownUpdate() async throws {
        var reply = try response()
        let app = service(fetch: { reply })
        await app.check()
        for failed in [
            AppUpdateResponse(data: Data("not json".utf8), status: 200),
            try response(status: 500), try response(status: 302)
        ] {
            reply = failed
            await app.check(force: true)
            XCTAssertEqual(app.status, .failed)
            XCTAssertEqual(app.availableRelease?.version, "2.2.1")
        }
    }

    func testRateLimitHTTPDateAndInvalidHeaderUseBoundedBackoff() async throws {
        for header in ["NaN", "-1", "999999999", "Thu, 01 Jan 2099 00:00:00 GMT"] {
            defaults.removePersistentDomain(forName: suite)
            var requests = 0
            let app = service(fetch: {
                requests += 1; return try self.response(status: 403, retryAfter: header)
            })
            await app.check()
            await app.check(force: true)
            XCTAssertEqual(requests, 1)
            now += AppUpdateService.checkInterval + 1
            await app.check(force: true)
            XCTAssertEqual(requests, 2)
        }
    }

    func testCancelledFlightCanBeCheckedAgainWithoutOverlap() async throws {
        var continuation: CheckedContinuation<AppUpdateResponse, Error>?
        var requests = 0
        let app = service(fetch: {
            requests += 1
            if requests == 1 {
                return try await withCheckedThrowingContinuation { continuation = $0 }
            }
            return try self.response()
        })
        let first = Task { await app.check() }
        while continuation == nil { await Task.yield() }
        app.stop()
        continuation?.resume(returning: try response())
        await first.value
        await app.check(force: true)
        XCTAssertEqual(requests, 2)
        XCTAssertEqual(app.availableRelease?.version, "2.2.1")
    }

    func testMalformedPersistedReleaseIsDiscardedAndNewInstallClearsUpdate() async throws {
        let app = service(fetch: { try self.response() })
        await app.check()
        XCTAssertNil(service(fetch: { try self.response() }, installed: "2.2.1").availableRelease)
        defaults.set(Data("{broken}".utf8), forKey: "updates.availableRelease")
        XCTAssertNil(service(fetch: { try self.response() }).availableRelease)
    }

    func testDecodesVerifiedDownloadableAssetAndRejectsUntrustedAssets() throws {
        let validSHA = String(repeating: "a", count: 64)
        let validPayload = try JSONSerialization.data(withJSONObject: [
            "tag_name": "v2.3.0",
            "html_url": "https://github.com/ForLess01/Nuvi_STT/releases/tag/v2.3.0",
            "draft": false,
            "prerelease": false,
            "assets": [
                [
                    "name": "Nuvi.zip",
                    "browser_download_url": "https://github.com/ForLess01/Nuvi_STT/releases/download/v2.3.0/Nuvi.zip",
                    "size": 4_975_253,
                    "digest": "sha256:\(validSHA.uppercased())"
                ]
            ]
        ])
        let release = try AppRelease.decode(validPayload)
        XCTAssertEqual(
            release.asset?.downloadURL.absoluteString,
            "https://github.com/ForLess01/Nuvi_STT/releases/download/v2.3.0/Nuvi.zip")
        XCTAssertEqual(release.asset?.sha256, validSHA)
        XCTAssertEqual(release.asset?.size, 4_975_253)

        // Untrusted asset URL or invalid digest drops asset while keeping release metadata.
        let badAssets: [[[String: Any]]] = [
            [
                [
                    "name": "Nuvi.zip",
                    "browser_download_url": "https://evil.example/ForLess01/Nuvi_STT/releases/download/v2.3.0/Nuvi.zip",
                    "size": 1000,
                    "digest": "sha256:\(validSHA)"
                ]
            ],
            [
                [
                    "name": "Nuvi.zip",
                    "browser_download_url": "https://github.com/ForLess01/Nuvi_STT/releases/download/v2.3.0/Nuvi.zip",
                    "size": 1000,
                    "digest": "sha256:not-hex"
                ]
            ],
            [
                [
                    "name": "Nuvi.zip",
                    "browser_download_url": "https://github.com/ForLess01/Nuvi_STT/releases/download/v2.3.0/Nuvi.zip",
                    "size": Int64(200_000_000),
                    "digest": "sha256:\(validSHA)"
                ]
            ]
        ]
        for assets in badAssets {
            let payload = try JSONSerialization.data(withJSONObject: [
                "tag_name": "v2.3.0",
                "html_url": "https://github.com/ForLess01/Nuvi_STT/releases/tag/v2.3.0",
                "draft": false,
                "prerelease": false,
                "assets": assets
            ])
            let decoded = try AppRelease.decode(payload)
            XCTAssertEqual(decoded.version, "2.3.0")
            XCTAssertNil(decoded.asset)
        }
    }

    func testDownloadRedirectAllowlistRejectsUntrustedHostsAndSchemes() {
        let trusted = [
            "https://github.com/ForLess01/Nuvi_STT/releases/download/v2.3.0/Nuvi.zip",
            "https://objects.githubusercontent.com/github-production-release-asset/12345",
            "https://release-assets.githubusercontent.com/github-production-release-asset/12345",
            "https://github-releases.githubusercontent.com/12345"
        ]
        for raw in trusted {
            XCTAssertTrue(AppUpdateArchiveDownloader.isTrustedDownloadRedirect(URL(string: raw)!), raw)
        }

        let untrusted = [
            "http://github.com/ForLess01/Nuvi_STT/releases/download/v2.3.0/Nuvi.zip",
            "https://objects.githubusercontent.com.evil.test/Nuvi.zip",
            "https://github.com:8443/ForLess01/Nuvi_STT/releases/download/v2.3.0/Nuvi.zip",
            "https://user@objects.githubusercontent.com/Nuvi.zip",
            "https://example.com/Nuvi.zip"
        ]
        for raw in untrusted {
            XCTAssertFalse(AppUpdateArchiveDownloader.isTrustedDownloadRedirect(URL(string: raw)!), raw)
        }
    }

    func testVerifierEnforcesSameTeamEntitlementsArchAndVersionMonotonicity() throws {
        let current = AppBundleInspection(
            bundleIdentifier: "com.nuvi.app",
            shortVersion: "2.2.3",
            teamIdentifier: "A2B56D7U5G",
            isIssuedByApple: true,
            isAdHoc: false,
            hasHardenedRuntime: true,
            strictSignatureValid: true,
            entitlements: ["com.apple.security.device.audio-input": true],
            hasArm64Executable: true
        )
        let validCandidate = AppBundleInspection(
            bundleIdentifier: "com.nuvi.app",
            shortVersion: "2.3.0",
            teamIdentifier: "A2B56D7U5G",
            isIssuedByApple: true,
            isAdHoc: false,
            hasHardenedRuntime: true,
            strictSignatureValid: true,
            entitlements: ["com.apple.security.device.audio-input": true],
            hasArm64Executable: true
        )

        XCTAssertNoThrow(
            try AppUpdateVerifier.validateCandidate(
                current: current,
                candidate: validCandidate,
                expectedVersion: "2.3.0",
                installedVersion: "2.2.3"
            ))

        let rejectedCandidates: [(String, AppBundleInspection)] = [
            (
                "invalid signature",
                AppBundleInspection(
                    bundleIdentifier: "com.nuvi.app", shortVersion: "2.3.0", teamIdentifier: "A2B56D7U5G", isIssuedByApple: true, isAdHoc: false,
                    hasHardenedRuntime: true, strictSignatureValid: false, entitlements: current.entitlements, hasArm64Executable: true)
            ),
            (
                "ad-hoc signature",
                AppBundleInspection(
                    bundleIdentifier: "com.nuvi.app", shortVersion: "2.3.0", teamIdentifier: "A2B56D7U5G", isIssuedByApple: true, isAdHoc: true,
                    hasHardenedRuntime: true, strictSignatureValid: true, entitlements: current.entitlements, hasArm64Executable: true)
            ),
            (
                "no hardened runtime",
                AppBundleInspection(
                    bundleIdentifier: "com.nuvi.app", shortVersion: "2.3.0", teamIdentifier: "A2B56D7U5G", isIssuedByApple: true, isAdHoc: false,
                    hasHardenedRuntime: false, strictSignatureValid: true, entitlements: current.entitlements, hasArm64Executable: true)
            ),
            (
                "wrong team",
                AppBundleInspection(
                    bundleIdentifier: "com.nuvi.app", shortVersion: "2.3.0", teamIdentifier: "EVILTEAM99", isIssuedByApple: true, isAdHoc: false,
                    hasHardenedRuntime: true, strictSignatureValid: true, entitlements: current.entitlements, hasArm64Executable: true)
            ),
            (
                "not issued by Apple",
                AppBundleInspection(
                    bundleIdentifier: "com.nuvi.app", shortVersion: "2.3.0", teamIdentifier: "A2B56D7U5G", isIssuedByApple: false, isAdHoc: false,
                    hasHardenedRuntime: true, strictSignatureValid: true, entitlements: current.entitlements, hasArm64Executable: true)
            ),
            (
                "extra entitlement",
                AppBundleInspection(
                    bundleIdentifier: "com.nuvi.app", shortVersion: "2.3.0", teamIdentifier: "A2B56D7U5G", isIssuedByApple: true, isAdHoc: false,
                    hasHardenedRuntime: true, strictSignatureValid: true,
                    entitlements: ["com.apple.security.device.audio-input": true, "com.apple.security.cs.disable-library-validation": true],
                    hasArm64Executable: true)
            ),
            (
                "non-arm64",
                AppBundleInspection(
                    bundleIdentifier: "com.nuvi.app", shortVersion: "2.3.0", teamIdentifier: "A2B56D7U5G", isIssuedByApple: true, isAdHoc: false,
                    hasHardenedRuntime: true, strictSignatureValid: true, entitlements: current.entitlements, hasArm64Executable: false)
            ),
            (
                "downgrade",
                AppBundleInspection(
                    bundleIdentifier: "com.nuvi.app", shortVersion: "2.2.2", teamIdentifier: "A2B56D7U5G", isIssuedByApple: true, isAdHoc: false,
                    hasHardenedRuntime: true, strictSignatureValid: true, entitlements: current.entitlements, hasArm64Executable: true)
            ),
            (
                "wrong bundle id",
                AppBundleInspection(
                    bundleIdentifier: "com.evil.app", shortVersion: "2.3.0", teamIdentifier: "A2B56D7U5G", isIssuedByApple: true, isAdHoc: false,
                    hasHardenedRuntime: true, strictSignatureValid: true, entitlements: current.entitlements, hasArm64Executable: true)
            )
        ]
        for (label, candidate) in rejectedCandidates {
            XCTAssertThrowsError(
                try AppUpdateVerifier.validateCandidate(
                    current: current,
                    candidate: candidate,
                    expectedVersion: "2.3.0",
                    installedVersion: "2.2.3"
                ),
                "Expected rejection for \(label)"
            )
        }
    }

    func testArm64MachODetectorDistinguishesArm64FatAndX86() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("NuviMachOTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        func writeBytes(_ bytes: [UInt8], name: String) throws -> URL {
            let url = dir.appendingPathComponent(name)
            try Data(bytes).write(to: url)
            return url
        }

        // Thin 64-bit arm64 Mach-O: magic 0xFEEDFACF (LE), cputype 0x0100000C (LE)
        let arm64Thin = try writeBytes([0xCF, 0xFA, 0xED, 0xFE, 0x0C, 0x00, 0x00, 0x01], name: "arm64")
        XCTAssertTrue(AppUpdateVerifier.isArm64MachO(at: arm64Thin))

        // Thin 64-bit x86_64 Mach-O: magic 0xFEEDFACF (LE), cputype 0x01000007 (LE)
        let x86Thin = try writeBytes([0xCF, 0xFA, 0xED, 0xFE, 0x07, 0x00, 0x00, 0x01], name: "x86")
        XCTAssertFalse(AppUpdateVerifier.isArm64MachO(at: x86Thin))

        // Universal Fat Mach-O (BE): 0xCAFEBABE, nfat=1, cputype 0x0100000C + 16 pad bytes
        let fatArm64 = try writeBytes([0xCA, 0xFE, 0xBA, 0xBE, 0x00, 0x00, 0x00, 0x01, 0x01, 0x00, 0x00, 0x0C] + Array(repeating: 0, count: 16), name: "fat")
        XCTAssertTrue(AppUpdateVerifier.isArm64MachO(at: fatArm64))
    }

    func testInstallerStagesBackupVerifiesSpawnsHelperAndTerminatesOnSuccess() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("NuviInstallerTest-\(UUID().uuidString)")
        let appsDir = root.appendingPathComponent("Applications", isDirectory: true)
        let backupRoot = root.appendingPathComponent("Backups", isDirectory: true)
        let installedApp = appsDir.appendingPathComponent("Nuvi.app", isDirectory: true)
        try FileManager.default.createDirectory(at: installedApp, withIntermediateDirectories: true)
        try Data("old".utf8).write(to: installedApp.appendingPathComponent("marker"))
        defer { try? FileManager.default.removeItem(at: root) }

        for (age, name) in ["rollback.new111", "rollback.selfupdate.AB12", "rollback.old111", "rollback.backup", "saved-by-hand"].enumerated() {
            let app = backupRoot.appendingPathComponent("\(name)/Nuvi.app", isDirectory: true)
            try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
            try FileManager.default.setAttributes(
                [.modificationDate: Date(timeIntervalSince1970: 1_000_000 - Double(age))],
                ofItemAtPath: app.deletingLastPathComponent().path)
            if name != "rollback.backup" {
                XCTAssertEqual(setxattr(app.deletingLastPathComponent().path, "com.nuvi.app.rollback", "1", 1, 0, 0), 0)
            }
        }

        let sha = String(repeating: "b", count: 64)
        let release = AppRelease(
            tag: "v2.3.0",
            url: URL(string: "https://github.com/ForLess01/Nuvi_STT/releases/tag/v2.3.0")!,
            asset: AppRelease.Asset(
                downloadURL: URL(string: "https://github.com/ForLess01/Nuvi_STT/releases/download/v2.3.0/Nuvi.zip")!,
                sha256: sha,
                size: 1234
            )
        )

        final class HelperRecorder: @unchecked Sendable {
            var args: (pid: Int32, target: URL, staged: URL, stageDir: URL, rollback: URL)?
            var states: [AppUpdateInstallState] = []
            var terminated = false
        }
        let recorder = HelperRecorder()

        let installer = AppUpdateInstaller(
            currentAppURL: { installedApp },
            backupRootURL: { backupRoot },
            downloadArchive: { _, destination, onProgress in
                try Data("zip".utf8).write(to: destination)
                onProgress(0.5)
                onProgress(1.0)
            },
            extractArchive: { _, extractDir in
                let extracted = extractDir.appendingPathComponent("Nuvi.app", isDirectory: true)
                try FileManager.default.createDirectory(at: extracted, withIntermediateDirectories: true)
                try Data("new".utf8).write(to: extracted.appendingPathComponent("marker"))
            },
            copyBundle: { source, destination in
                try FileManager.default.copyItem(at: source, to: destination)
            },
            inspectBundle: { appURL in
                let isCurrent = appURL.standardizedFileURL == installedApp.standardizedFileURL
                return AppBundleInspection(
                    bundleIdentifier: "com.nuvi.app",
                    shortVersion: isCurrent ? "2.2.3" : "2.3.0",
                    teamIdentifier: "A2B56D7U5G",
                    isIssuedByApple: true,
                    isAdHoc: false,
                    hasHardenedRuntime: true,
                    strictSignatureValid: true,
                    entitlements: ["com.apple.security.device.audio-input": true],
                    hasArm64Executable: true
                )
            },
            spawnHelper: { pid, target, staged, stageDir, rollback in
                recorder.args = (pid, target, staged, stageDir, rollback)
            },
            terminateApp: {
                recorder.terminated = true
            },
            currentPID: { 4242 }
        )

        try await installer.install(release: release, installedVersion: "2.2.3") { state in
            recorder.states.append(state)
        }

        XCTAssertTrue(recorder.terminated)
        let args = try XCTUnwrap(recorder.args)
        XCTAssertEqual(args.pid, 4242)
        XCTAssertEqual(args.target, installedApp.standardizedFileURL)
        XCTAssertEqual(try Data(contentsOf: args.rollback.appendingPathComponent("marker")), Data("old".utf8))
        XCTAssertEqual(try Data(contentsOf: args.staged.appendingPathComponent("marker")), Data("new".utf8))
        XCTAssertTrue(recorder.states.contains(.verifying))
        XCTAssertEqual(recorder.states.last, .installing)
        XCTAssertEqual(
            Set(try FileManager.default.contentsOfDirectory(atPath: backupRoot.path)),
            [args.rollback.deletingLastPathComponent().lastPathComponent, "rollback.new111", "rollback.selfupdate.AB12", "rollback.backup", "saved-by-hand"],
            "The last three copies stay, and folders Nuvi did not make"
        )
        XCTAssertGreaterThan(getxattr(args.rollback.deletingLastPathComponent().path, "com.nuvi.app.rollback", nil, 0, 0, 0), 0)
    }

    func testInstallerCleansStagingAndDoesNotTerminateOnVerificationOrHelperFailure() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("NuviInstallerFailTest-\(UUID().uuidString)")
        let appsDir = root.appendingPathComponent("Applications", isDirectory: true)
        let backupRoot = root.appendingPathComponent("Backups", isDirectory: true)
        let installedApp = appsDir.appendingPathComponent("Nuvi.app", isDirectory: true)
        try FileManager.default.createDirectory(at: installedApp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let sha = String(repeating: "d", count: 64)
        let release = AppRelease(
            tag: "v2.3.0",
            url: URL(string: "https://github.com/ForLess01/Nuvi_STT/releases/tag/v2.3.0")!,
            asset: AppRelease.Asset(
                downloadURL: URL(string: "https://github.com/ForLess01/Nuvi_STT/releases/download/v2.3.0/Nuvi.zip")!,
                sha256: sha,
                size: 1234
            )
        )

        final class StageRecorder: @unchecked Sendable {
            var dir: URL?
            var terminated = false
        }
        let stageRecorder = StageRecorder()

        let installer = AppUpdateInstaller(
            currentAppURL: { installedApp },
            backupRootURL: { backupRoot },
            downloadArchive: { _, destination, _ in try Data("zip".utf8).write(to: destination) },
            extractArchive: { _, extractDir in
                try FileManager.default.createDirectory(
                    at: extractDir.appendingPathComponent("Nuvi.app", isDirectory: true),
                    withIntermediateDirectories: true
                )
            },
            copyBundle: { source, destination in
                try FileManager.default.copyItem(at: source, to: destination)
            },
            inspectBundle: { appURL in
                let isCurrent = appURL.standardizedFileURL == installedApp.standardizedFileURL
                return AppBundleInspection(
                    bundleIdentifier: "com.nuvi.app",
                    shortVersion: isCurrent ? "2.2.3" : "2.3.0",
                    teamIdentifier: "A2B56D7U5G",
                    isIssuedByApple: true,
                    isAdHoc: false,
                    hasHardenedRuntime: true,
                    strictSignatureValid: true,
                    entitlements: ["com.apple.security.device.audio-input": true],
                    hasArm64Executable: true
                )
            },
            spawnHelper: { _, _, _, stageDir, _ in
                stageRecorder.dir = stageDir
                throw AppUpdateInstallError.launchHelperFailed("spawn denied")
            },
            terminateApp: { stageRecorder.terminated = true },
            currentPID: { 4242 }
        )

        do {
            try await installer.install(release: release, installedVersion: "2.2.3") { _ in }
            XCTFail("Expected launchHelperFailed error")
        } catch let error as AppUpdateInstallError {
            XCTAssertEqual(error, .launchHelperFailed("spawn denied"))
        }

        XCTAssertFalse(stageRecorder.terminated)
        let stageDir = try XCTUnwrap(stageRecorder.dir)
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: stageDir.path),
            "Failed helper launch must clean up destination staging directory")
    }

    func testServiceInstallFlowHandlesSuccessFailureAndCancellation() async throws {
        let sha = String(repeating: "c", count: 64)
        let data = try JSONSerialization.data(withJSONObject: [
            "tag_name": "v2.3.0",
            "html_url": "https://github.com/ForLess01/Nuvi_STT/releases/tag/v2.3.0",
            "draft": false,
            "prerelease": false,
            "assets": [
                [
                    "name": "Nuvi.zip",
                    "browser_download_url": "https://github.com/ForLess01/Nuvi_STT/releases/download/v2.3.0/Nuvi.zip",
                    "size": 4096,
                    "digest": "sha256:\(sha)"
                ]
            ]
        ])
        let reply = AppUpdateResponse(data: data, status: 200)

        // Failure surfaces message cleanly without losing availableRelease.
        let failing = AppUpdateService(
            installedVersion: "2.2.3",
            defaults: defaults,
            now: { self.now },
            fetch: { reply },
            notify: { _ in .delivered },
            install: { _, _, onState in
                onState(.downloading(progress: 0.4))
                throw AppUpdateInstallError.checksumMismatch
            }
        )
        await failing.check(force: true)
        XCTAssertTrue(failing.canInstallAvailableRelease)
        await failing.installAvailableRelease()
        if case .failed(let message) = failing.installState {
            XCTAssertTrue(message.contains("SHA-256"))
        } else {
            XCTFail("Expected failed install state")
        }
        XCTAssertEqual(failing.availableRelease?.version, "2.3.0")

        // Cancellation resets state to idle.
        defaults.removePersistentDomain(forName: suite)
        var installStarted = false
        let cancellable = AppUpdateService(
            installedVersion: "2.2.3",
            defaults: defaults,
            now: { self.now },
            fetch: { reply },
            notify: { _ in .delivered },
            install: { _, _, onState in
                onState(.downloading(progress: 0.2))
                installStarted = true
                try await Task.sleep(nanoseconds: 5_000_000_000)
            }
        )
        await cancellable.check(force: true)
        let task = Task { await cancellable.installAvailableRelease() }
        while !installStarted { await Task.yield() }
        cancellable.cancelInstall()
        await task.value
        XCTAssertEqual(cancellable.installState, .idle)
    }
}
