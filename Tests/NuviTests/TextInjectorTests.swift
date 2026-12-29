import AppKit
import XCTest
@testable import Nuvi

final class TextInjectorTests: XCTestCase {
    /// Some apps keep secure input on all the time, so a field known to be normal is not private.
    func testOnlyPasswordFieldsArePrivate() {
        XCTAssertTrue(TextInjector.isPrivate(.secure, isSecureInput: false))
        XCTAssertTrue(TextInjector.isPrivate(.unknown, isSecureInput: true))
        XCTAssertFalse(TextInjector.isPrivate(.unknown, isSecureInput: false))
        XCTAssertFalse(TextInjector.isPrivate(.nonSecure, isSecureInput: true))
    }

    func testUntrustedPreflightNeverSelectsClipboardFallback() {
        XCTAssertEqual(
            TextInjector.preflightPolicy(isAccessibilityTrusted: false),
            .directTypingWithoutClipboard
        )
        XCTAssertEqual(
            TextInjector.preflightPolicy(isAccessibilityTrusted: true),
            .classifyFocusedTarget
        )
    }

    func testAFailedPasteIsNeverReportedAsInserted() {
        guard case .manualFallback(.eventsNotSent) = TextInjector.pasteAttemptResult(didPaste: false) else {
            return XCTFail("A failed clipboard paste must not claim insertion")
        }
        guard case .inserted = TextInjector.pasteAttemptResult(didPaste: true) else {
            return XCTFail("A successful clipboard paste should report insertion")
        }
    }

    func testFailedClipboardPasteRestoresTheOriginalContents() {
        let pasteboard = NSPasteboard(name: .init("NuviTests.TextInjector.\(UUID().uuidString)"))
        let original = "already copied"
        let dictated = "new transcription"

        for restoreClipboard in [true, false] {
            pasteboard.clearContents()
            XCTAssertTrue(pasteboard.setString(original, forType: .string))

            let didPaste = TextInjector.pasteViaClipboard(
                dictated,
                restoreClipboard: restoreClipboard,
                pasteboard: pasteboard,
                sendPaste: { false }
            )

            XCTAssertFalse(didPaste)
            XCTAssertEqual(pasteboard.string(forType: .string), original)
        }
    }

    @MainActor
    func testTwoQuickPastesGiveBackTheOriginalClipboard() async throws {
        let pasteboard = NSPasteboard(name: .init("NuviTests.TextInjector.\(UUID().uuidString)"))
        pasteboard.clearContents()
        pasteboard.setString("original", forType: .string)
        for text in ["first", "second"] {
            XCTAssertTrue(
                TextInjector.pasteViaClipboard(
                    text, restoreClipboard: true, pasteboard: pasteboard, sendPaste: { true }
                ))
        }
        // A slow app may read the clipboard well after the shortcut.
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertEqual(pasteboard.string(forType: .string), "second")
        try await Task.sleep(for: .milliseconds(800))
        XCTAssertEqual(pasteboard.string(forType: .string), "original")
    }

    func testClipboardRestoreDoesNotOverwriteNewOwnershipWithIdenticalText() {
        let pasteboard = NSPasteboard(name: .init("NuviTests.TextInjector.\(UUID().uuidString)"))
        pasteboard.clearContents()
        pasteboard.setString("original", forType: .string)
        let snapshot = PasteboardSnapshot.capture(from: pasteboard)
        pasteboard.clearContents()
        pasteboard.setString("dictated", forType: .string)
        let writeCount = pasteboard.changeCount
        pasteboard.clearContents()
        pasteboard.setString("dictated", forType: .string)
        snapshot.restore(to: pasteboard, ifCurrentStringIs: "dictated", changeCount: writeCount)
        XCTAssertEqual(pasteboard.string(forType: .string), "dictated")
    }

    func testSecureFieldWinsOverAIEditorAndBrowserRoutes() {
        XCTAssertEqual(
            TextInjector.route(
                frontmost: "com.openai.codex",
                focusedRole: "AXTextArea",
                focusedSubrole: "AXSecureTextField",
                isSecure: true
            ),
            .secureDirectTyping
        )
    }

    func testAIEditorUsesVerifiedAXValueRoute() {
        XCTAssertEqual(
            TextInjector.route(
                frontmost: "com.anthropic.claudefordesktop",
                focusedRole: "AXTextArea",
                focusedSubrole: "AXTextInput",
                isSecure: false,
                hasFocusedElement: true,
                isInsideWebArea: false
            ),
            .aiEditorAXValue
        )
    }

    func testBrowserUsesClipboardRouteOnlyForNonSecureFields() {
        XCTAssertEqual(
            TextInjector.route(
                frontmost: "com.apple.Safari",
                focusedRole: "AXTextField",
                focusedSubrole: "AXSearchField",
                isSecure: false,
                hasFocusedElement: true,
                isInsideWebArea: false
            ),
            .webClipboardPaste
        )
    }

    func testSemanticPlaceholderIsRemovedOnlyWhenCharacterCountProvesNoCommittedText() {
        XCTAssertEqual(
            TextInjector.sanitizedEditableValue(
                "Do anything",
                semanticPlaceholder: "Do anything",
                committedCharacterCount: 0,
                descriptionGhostTexts: []
            ),
            ""
        )

        XCTAssertEqual(
            TextInjector.sanitizedEditableValue(
                "Do anything",
                semanticPlaceholder: "Do anything",
                committedCharacterCount: 11,
                descriptionGhostTexts: []
            ),
            "Do anything"
        )
    }

    func testAIEditorDefersToNativeInputWhenPromptMetadataMirrorsAXValue() {
        XCTAssertTrue(
            TextInjector.requiresNativeEditorInput(
                sanitizedValue: "Escribe cualquier cosa"
            )
        )
    }

    func testAIEditorDefersToNativeInputForAmbiguousTextAtZeroCaret() {
        XCTAssertTrue(
            TextInjector.requiresNativeEditorInput(
                sanitizedValue: "Dynamic suggestion"
            )
        )
    }

    func testAIEditorDefersCommittedTextSoTheAppPreservesItsOwnCaretSemantics() {
        XCTAssertTrue(
            TextInjector.requiresNativeEditorInput(
                sanitizedValue: "Existing committed text"
            )
        )
    }

    func testAIEditorNativeFallbackPreservesAmbiguousRealTextInsteadOfDeletingIt() {
        XCTAssertTrue(
            TextInjector.requiresNativeEditorInput(
                sanitizedValue: "Real text with caret at start"
            )
        )
    }

    func testAIEditorKeepsAXValuePathOnlyForAProvenEmptyEditor() {
        XCTAssertFalse(TextInjector.requiresNativeEditorInput(sanitizedValue: ""))
    }

    func testMultilineSemanticPlaceholderIsRemovedConservatively() {
        let placeholder = "Ask anything\nUse @ to add context"
        XCTAssertEqual(
            TextInjector.sanitizedEditableValue(
                placeholder,
                semanticPlaceholder: placeholder,
                committedCharacterCount: 0,
                descriptionGhostTexts: []
            ),
            ""
        )
    }

    func testDescriptionTextWithCommittedCharactersIsPreserved() {
        XCTAssertEqual(
            TextInjector.sanitizedEditableValue(
                "Existing prompt\nType / for commands",
                semanticPlaceholder: nil,
                committedCharacterCount: 15,
                descriptionGhostTexts: ["Type / for commands"]
            ),
            "Existing prompt\nType / for commands"
        )
        XCTAssertEqual(
            TextInjector.sanitizedEditableValue(
                "Ask for follow-up changes",
                semanticPlaceholder: nil,
                committedCharacterCount: 25,
                descriptionGhostTexts: ["Ask for follow-up changes"]
            ),
            "Ask for follow-up changes"
        )
    }

    func testAncestorWebAreaSelectsWebRouteWithoutBundleID() {
        XCTAssertTrue(TextInjector.containsWebArea(ancestorRoles: ["AXGroup", "AXWebArea", "AXWindow"]))
        XCTAssertEqual(
            TextInjector.route(
                frontmost: "com.example.embedded-browser",
                focusedRole: "AXTextArea",
                focusedSubrole: "AXTextInput",
                isSecure: false,
                hasFocusedElement: true,
                isInsideWebArea: true
            ),
            .webClipboardPaste
        )
    }

    func testUnknownFocusedTargetNeverSelectsClipboardRoute() {
        XCTAssertEqual(
            TextInjector.route(
                frontmost: "com.apple.Safari",
                focusedRole: "?",
                focusedSubrole: "?",
                isSecure: false,
                hasFocusedElement: false,
                isInsideWebArea: false
            ),
            .unknownFocusedTarget
        )
    }

    func testPresentButUnreadableFocusedElementNeverSelectsClipboardRoute() {
        XCTAssertEqual(
            TextInjector.route(
                frontmost: "com.apple.Safari",
                focusedRole: "?",
                focusedSubrole: "?",
                isSecure: false,
                hasFocusedElement: true,
                hasReadableAXMetadata: false,
                isInsideWebArea: false
            ),
            .unknownFocusedTarget
        )
    }

    func testAncestorZeroCharacterCountCannotAuthorizeRemovingTargetValue() {
        let target = TextInjector.EditorNodeMetadata(
            semanticPlaceholder: nil,
            committedCharacterCount: nil,
            description: nil
        )
        let ancestor = TextInjector.EditorNodeMetadata(
            semanticPlaceholder: "Do anything",
            committedCharacterCount: 0,
            description: "Type / for commands"
        )
        let metadata = TextInjector.resolveEditorTextMetadata(target: target, ancestors: [ancestor])

        XCTAssertNil(metadata.semanticPlaceholder)
        XCTAssertNil(metadata.committedCharacterCount)
        XCTAssertFalse(metadata.descriptionGhostTexts.contains("Type / for commands"))
        XCTAssertEqual(
            TextInjector.sanitizedEditableValue(
                "Do anything",
                semanticPlaceholder: metadata.semanticPlaceholder,
                committedCharacterCount: metadata.committedCharacterCount,
                descriptionGhostTexts: metadata.descriptionGhostTexts
            ),
            "Do anything"
        )
    }

    func testAXValuePrewriteTreatsAbsentAsEmptyButUnreadableAsUnsafe() {
        XCTAssertEqual(TextInjector.prewriteValue(from: .absent), .available(""))
        XCTAssertEqual(TextInjector.prewriteValue(from: .value("existing")), .available("existing"))
        XCTAssertEqual(TextInjector.prewriteValue(from: .unreadable), .unsafe)
    }

    func testProductionAXContinuationBlocksAllFallbackAfterAttemptedWrite() {
        for unavailableFallback in TextInjector.AXUnavailableFallback.allCases {
            XCTAssertEqual(
                TextInjector.continuation(
                    after: .attemptedUnverified,
                    whenUnavailable: unavailableFallback
                ),
                .failed(.notConfirmed)
            )
            XCTAssertEqual(
                TextInjector.continuation(
                    after: .interrupted,
                    whenUnavailable: unavailableFallback
                ),
                .failed(.targetChanged)
            )
            // Nothing was written: pasting cannot duplicate the text.
            XCTAssertEqual(
                TextInjector.continuation(
                    after: .unsafePrewrite,
                    whenUnavailable: unavailableFallback
                ),
                .continueWith(.clipboardPaste)
            )
        }
    }

    func testProductionAXContinuationAllowsOnlyDesignedUnavailableFallback() {
        XCTAssertEqual(
            TextInjector.continuation(after: .unavailable, whenUnavailable: .clipboardPaste),
            .continueWith(.clipboardPaste)
        )
        XCTAssertEqual(
            TextInjector.continuation(after: .unavailable, whenUnavailable: .nextAXTarget),
            .continueWith(.nextAXTarget)
        )
        XCTAssertEqual(
            TextInjector.continuation(after: .unavailable, whenUnavailable: .directTyping),
            .continueWith(.directTyping)
        )
        XCTAssertEqual(
            TextInjector.continuation(after: .verified, whenUnavailable: .clipboardPaste),
            .inserted
        )
    }

    func testTheAppMayFormatTheInsertedText() {
        let plain = TextInjector.EditorTextMetadata(
            semanticPlaceholder: nil, committedCharacterCount: nil, descriptionGhostTexts: []
        )
        func confirms(_ after: String, before: String = "Hi", inserted: String = "\"it's\" done...") -> Bool {
            TextInjector.confirmsInsertion(
                after, before: before, inserted: inserted, expected: before + inserted, metadata: plain
            )
        }
        XCTAssertTrue(confirms("Hi\"it's\" done..."))
        XCTAssertTrue(confirms("Hi \u{201C}It\u{2019}s\u{201D}\u{00A0}done\u{2026}\n"))
        XCTAssertFalse(confirms("Hi"), "Nothing arrived")
        XCTAssertFalse(confirms("Hi there"), "Something else arrived")
        XCTAssertFalse(confirms("yes!", before: "yes", inserted: "yes"), "It was already there")
        XCTAssertTrue(confirms("yes, yes", before: "yes", inserted: "yes"))
        XCTAssertTrue(
            TextInjector.confirmsInsertion(
                "say hello now", before: "say hello now", inserted: "hello", expected: "say hello now", metadata: plain
            ), "Dictating what is selected leaves the field as it was")
    }

    func testWordsOfAMirroredPlaceholderAreNotTheInsertedText() {
        let empty = TextInjector.EditorTextMetadata(
            semanticPlaceholder: "How can I help you today?", committedCharacterCount: 0,
            descriptionGhostTexts: ["Escribe una nota"]
        )
        for (shown, dictated) in [("How can I help you today?", "help"), ("Escribe una nota", "No")] {
            XCTAssertFalse(
                TextInjector.confirmsInsertion(
                    shown, before: "", inserted: dictated, expected: dictated, metadata: empty
                ), dictated)
        }
    }

    /// An unknown field is copied, so one readable sign of a password is enough.
    func testAPartlyReadablePasswordFieldIsStillSecure() {
        let secure = TextInjector.AXStringAttributeRead.value("AXSecureTextField")
        let field = TextInjector.AXStringAttributeRead.value("AXTextField")
        XCTAssertEqual(
            TextInjector.classifyTargetSecurity(
                focusedRole: .unreadable, focusedSubrole: secure, editableRole: nil, editableSubrole: nil), .secure)
        XCTAssertEqual(
            TextInjector.classifyTargetSecurity(
                focusedRole: field, focusedSubrole: secure, editableRole: field, editableSubrole: .unreadable), .secure)
        XCTAssertEqual(
            TextInjector.classifyTargetSecurity(
                focusedRole: field, focusedSubrole: .unreadable, editableRole: .unreadable, editableSubrole: secure), .secure)
    }

    func testATemporaryPasteIsMarkedForClipboardManagers() {
        let pasteboard = NSPasteboard(name: .init("NuviTests.TextInjector.\(UUID().uuidString)"))
        XCTAssertTrue(
            TextInjector.pasteViaClipboard(
                "dictated", restoreClipboard: true, pasteboard: pasteboard, sendPaste: { true }
            ))
        XCTAssertTrue(pasteboard.types?.contains(.init("org.nspasteboard.TransientType")) == true)
    }

    func testAnUnrecognizedFieldLeavesTheTextOnTheClipboard() {
        let pasteboard = NSPasteboard(name: .init("NuviTests.TextInjector.\(UUID().uuidString)"))
        guard case .manualFallback(.fieldNotRecognized) = TextInjector.copyUnrecognized("dictated", to: pasteboard) else {
            return XCTFail("The user must be told to paste it")
        }
        XCTAssertEqual(pasteboard.string(forType: .string), "dictated")
        XCTAssertTrue(pasteboard.types?.contains(TextInjector.concealedType) == true, "It may be a password")
    }

    func testElectronAppsAreRecognizedByTheirFramework() throws {
        let app = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).app")
        defer { try? FileManager.default.removeItem(at: app) }
        XCTAssertFalse(TextInjector.isElectronApp(app))
        try FileManager.default.createDirectory(
            at: app.appending(path: "Contents/Frameworks/Electron Framework.framework"), withIntermediateDirectories: true
        )
        XCTAssertTrue(TextInjector.isElectronApp(app))
    }

    func testZenDiaAndHeliumAreBrowsers() {
        for browser in ["app.zen-browser.zen", "company.thebrowser.dia", "net.imput.helium"] {
            func route(isSecure: Bool) -> TextInjector.InjectionRoute {
                TextInjector.route(
                    frontmost: browser, focusedRole: "AXTextField", focusedSubrole: "?", isSecure: isSecure
                )
            }
            XCTAssertEqual(route(isSecure: false), .webClipboardPaste)
            XCTAssertEqual(route(isSecure: true), .secureDirectTyping)
        }
    }

    func testPositiveCharacterCountPreservesDescriptionTextDuringReadback() {
        let metadata = TextInjector.EditorTextMetadata(
            semanticPlaceholder: nil,
            committedCharacterCount: 5,
            descriptionGhostTexts: ["Type / for commands"]
        )
        XCTAssertFalse(
            TextInjector.readbackMatchesExpected(
                "hello\nType / for commands",
                expected: "hello",
                metadata: metadata
            )
        )
    }

    func testSameNodeDescriptionCanBeRemovedOnlyWhenCharacterCountProvesEmpty() {
        let target = TextInjector.EditorNodeMetadata(
            semanticPlaceholder: nil,
            committedCharacterCount: 0,
            description: "Escribe aquí tu consulta"
        )
        let metadata = TextInjector.resolveEditorTextMetadata(target: target, ancestors: [])

        XCTAssertTrue(metadata.descriptionGhostTexts.contains("Escribe aquí tu consulta"))
        XCTAssertEqual(
            TextInjector.sanitizedEditableValue(
                "  Escribe aquí tu consulta\n",
                semanticPlaceholder: metadata.semanticPlaceholder,
                committedCharacterCount: metadata.committedCharacterCount,
                descriptionGhostTexts: metadata.descriptionGhostTexts
            ),
            ""
        )
    }

    func testSameNodeDescriptionMismatchIsPreservedEvenWithZeroCommittedCharacters() {
        let metadata = TextInjector.resolveEditorTextMetadata(
            target: TextInjector.EditorNodeMetadata(
                semanticPlaceholder: nil,
                committedCharacterCount: 0,
                description: "質問を入力してください"
            ),
            ancestors: []
        )

        XCTAssertEqual(
            TextInjector.sanitizedEditableValue(
                "実際の内容",
                semanticPlaceholder: metadata.semanticPlaceholder,
                committedCharacterCount: metadata.committedCharacterCount,
                descriptionGhostTexts: metadata.descriptionGhostTexts
            ),
            "実際の内容"
        )
    }

    func testSameNodeDescriptionIsPreservedWhenCharacterCountIsUnknown() {
        let metadata = TextInjector.resolveEditorTextMetadata(
            target: TextInjector.EditorNodeMetadata(
                semanticPlaceholder: nil,
                committedCharacterCount: nil,
                description: "Escribe aquí tu consulta"
            ),
            ancestors: []
        )

        XCTAssertTrue(metadata.descriptionGhostTexts.isEmpty)
        XCTAssertEqual(
            TextInjector.sanitizedEditableValue(
                "Escribe aquí tu consulta",
                semanticPlaceholder: metadata.semanticPlaceholder,
                committedCharacterCount: metadata.committedCharacterCount,
                descriptionGhostTexts: metadata.descriptionGhostTexts
            ),
            "Escribe aquí tu consulta"
        )
    }

    func testPartialUnreadableSecurityMetadataFailsClosed() {
        let classification = TextInjector.classifyTargetSecurity(
            focusedRole: .value("AXTextField"),
            focusedSubrole: .unreadable,
            editableRole: nil,
            editableSubrole: nil
        )

        XCTAssertEqual(classification, .unknown)
        XCTAssertEqual(
            TextInjector.route(
                frontmost: "com.apple.Safari",
                focusedRole: "AXTextField",
                focusedSubrole: "?",
                isSecure: false,
                hasFocusedElement: true,
                hasReadableAXMetadata: classification != .unknown,
                isInsideWebArea: false
            ),
            .unknownFocusedTarget
        )
    }

    func testUnsupportedSubroleIsLegitimateAbsenceButSecureValueIsDetected() {
        XCTAssertEqual(
            TextInjector.classifyTargetSecurity(
                focusedRole: .value("AXTextField"),
                focusedSubrole: .absent,
                editableRole: nil,
                editableSubrole: nil
            ),
            .nonSecure
        )
        XCTAssertEqual(
            TextInjector.classifyTargetSecurity(
                focusedRole: .value("AXTextField"),
                focusedSubrole: .value("AXSecureTextField"),
                editableRole: nil,
                editableSubrole: nil
            ),
            .secure
        )
    }

    func testGhostTextWithoutProvenanceIsPreserved() {
        let cleaned = TextInjector.editableValueRemovingGhostText(
            "Existing prompt\nType / for commands",
            ghostTexts: ["Type / for commands"]
        )
        XCTAssertEqual(cleaned, "Existing prompt\nType / for commands")
    }

    func testSelectionReplacementClampsStaleRange() {
        let replacement = TextInjector.replacingSelection(
            in: "hello",
            range: CFRange(location: 99, length: 20),
            with: "!"
        )
        XCTAssertEqual(replacement.value, "hello!")
        XCTAssertEqual(replacement.caretLocation, 6)
    }

    func testLiveRevisionTypesOnlyTheNewSuffix() {
        XCTAssertEqual(
            TextInjector.liveRevision(from: "Hello", to: "Hello world"),
            .init(backspaceCount: 0, suffix: " world")
        )
    }

    func testLiveRevisionReplacesAnUnstableSuffixByGraphemeCluster() {
        XCTAssertEqual(
            TextInjector.liveRevision(from: "I like café", to: "I like coffee"),
            .init(backspaceCount: 3, suffix: "offee")
        )
    }

    func testLiveCompletionNeverClaimsInsertionWithoutTargetReadback() {
        XCTAssertEqual(
            TextInjector.liveDeliveryConfirmation(
                updateSucceeded: true,
                readbackVerified: false
            ),
            .clipboardOnly
        )
        XCTAssertEqual(
            TextInjector.liveDeliveryConfirmation(
                updateSucceeded: false,
                readbackVerified: true
            ),
            .clipboardOnly
        )
        XCTAssertEqual(
            TextInjector.liveDeliveryConfirmation(
                updateSucceeded: true,
                readbackVerified: true
            ),
            .inserted
        )
    }

    func testCustomCanvasAndTerminalContainersUseClipboardPasteFallback() {
        let targets: [(String, String)] = [
            ("dev.rendo.rulo", "AXUnknown"),
            ("dev.rendo.rulo", "AXWindow"),
            ("com.mitchellh.ghostty", "AXGroup"),
            ("dev.zed.Zed", "AXGroup"),
            ("com.microsoft.VSCode", "AXScrollArea"),
            ("org.alacritty", "AXApplication"),
            ("net.kovidgoyal.kitty", "AXSplitGroup"),
            ("com.github.wez.wezterm", "AXGenericElement")
        ]
        for (bundle, role) in targets {
            XCTAssertTrue(
                TextInjector.shouldPasteIntoNonEditableTarget(frontmost: bundle, focusedRole: role),
                "Expected paste fallback for \(bundle) with role \(role)"
            )
        }
    }

    func testNonTextSystemAppsAndNonTextControlsNeverUseCanvasPasteFallback() {
        let excludedApps = [
            "com.apple.finder",
            "com.apple.dock",
            "com.apple.loginwindow",
            "com.apple.controlcenter",
            "com.apple.notificationcenterui",
            "com.apple.systempreferences",
            "com.apple.SystemSettings",
            "com.nuvi.app",
            "",
            "?"
        ]
        for bundle in excludedApps {
            XCTAssertFalse(
                TextInjector.shouldPasteIntoNonEditableTarget(frontmost: bundle, focusedRole: "AXWindow"),
                "System shell or unknown app \(bundle) must never receive canvas paste fallback"
            )
        }

        let nonTextControls = [
            "AXButton",
            "AXCheckBox",
            "AXRadioButton",
            "AXSlider",
            "AXMenuItem",
            "AXMenu",
            "AXTab",
            "AXTable",
            "AXOutline",
            "AXStaticText",
            "AXLink",
            "AXImage",
            "AXToolbar"
        ]
        for role in nonTextControls {
            XCTAssertFalse(
                TextInjector.shouldPasteIntoNonEditableTarget(frontmost: "dev.rendo.rulo", focusedRole: role),
                "Non-text AX control \(role) must fall back to clipboardOnly, not Cmd+V"
            )
        }
    }

    func testClampedLiveBackspaceNeverCrossesPreExistingText() {
        // Dropped paste: field still contains only the user's pre-existing words.
        XCTAssertEqual(
            TextInjector.clampedLiveBackspaceCount(
                requested: 12,
                trackedCount: 12,
                initialValue: "dos palabras ",
                currentValue: "dos palabras "
            ),
            0
        )
        // Partial insertion: only 2 characters landed beyond pre-existing words.
        XCTAssertEqual(
            TextInjector.clampedLiveBackspaceCount(
                requested: 10,
                trackedCount: 10,
                initialValue: "dos palabras ",
                currentValue: "dos palabras ho"
            ),
            2
        )
        // Unreadable canvas/web field: falls back to tracked live characters only.
        XCTAssertEqual(
            TextInjector.clampedLiveBackspaceCount(
                requested: 10,
                trackedCount: 4,
                initialValue: nil,
                currentValue: nil
            ),
            4
        )
    }

    func testLiveDeliveryConfirmationAcceptsUnavailableReadbackForCanvasTargets() {
        XCTAssertEqual(
            TextInjector.liveDeliveryConfirmation(updateSucceeded: true, readback: .confirmed),
            .inserted
        )
        XCTAssertEqual(
            TextInjector.liveDeliveryConfirmation(updateSucceeded: true, readback: .unavailable),
            .inserted
        )
        XCTAssertEqual(
            TextInjector.liveDeliveryConfirmation(updateSucceeded: true, readback: .unconfirmed),
            .clipboardOnly
        )
        XCTAssertEqual(
            TextInjector.liveDeliveryConfirmation(updateSucceeded: false, readback: .unavailable),
            .clipboardOnly
        )
    }

    func testLivePasteMarksClipboardAsTransientEvenWithoutAutoRestore() {
        let pasteboard = NSPasteboard(name: .init("NuviTests.TextInjector.\(UUID().uuidString)"))
        XCTAssertTrue(
            TextInjector.pasteViaClipboard(
                "live partial",
                restoreClipboard: false,
                markTransient: true,
                pasteboard: pasteboard,
                sendPaste: { true }
            ))
        XCTAssertTrue(pasteboard.types?.contains(TextInjector.transientType) == true)
    }
}
