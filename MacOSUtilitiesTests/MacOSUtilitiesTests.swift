import Testing
import AppKit
import Carbon.HIToolbox
import CoreImage
import IOKit.pwr_mgt
@testable import MacOSUtilities

struct MacOSUtilitiesTests {

    @MainActor
    @Test func storePrunesToMaxHistoryLength() {
        let store = ClipboardHistoryStore()
        store.updateMaxHistoryLength(3)

        for index in 0..<5 {
            store.add(makeEntry(text: "\(index)"))
        }

        #expect(store.entries.count == 3)
        #expect(store.entries.first?.preview.title == "4")
        #expect(store.entries.last?.preview.title == "2")
    }

    @MainActor
    @Test func storeDeduplicatesByFingerprintAndMovesNewestToTop() {
        let store = ClipboardHistoryStore()

        store.add(makeEntry(text: "same", capturedAt: Date(timeIntervalSince1970: 1)))
        store.add(makeEntry(text: "different", capturedAt: Date(timeIntervalSince1970: 2)))
        store.add(makeEntry(text: "same", capturedAt: Date(timeIntervalSince1970: 3)))

        #expect(store.entries.count == 2)
        #expect(store.entries.first?.preview.title == "same")
        #expect(store.entries.first?.capturedAt == Date(timeIntervalSince1970: 3))
    }

    @MainActor
    @Test func clearRemovesEntriesAndSelection() {
        let store = ClipboardHistoryStore()
        store.add(makeEntry(text: "hello"))

        store.clear()

        #expect(store.entries.isEmpty)
        #expect(store.selectedEntryID == nil)
    }

    @MainActor
    @Test func deleteRemovesOnlyRequestedEntry() {
        let store = ClipboardHistoryStore()
        let first = makeEntry(text: "first")
        let second = makeEntry(text: "second")
        store.add(first)
        store.add(second)
        store.selectedEntryID = first.id

        store.delete(first)

        #expect(store.entries.map(\.id) == [second.id])
        #expect(store.selectedEntryID == second.id)
    }

    @MainActor
    @Test func moveReordersSessionHistoryAndPreservesSelection() {
        let store = ClipboardHistoryStore()
        let first = makeEntry(text: "first")
        let second = makeEntry(text: "second")
        let third = makeEntry(text: "third")
        store.add(third)
        store.add(second)
        store.add(first)

        store.move(first, to: 2)

        #expect(store.entries.map(\.id) == [second.id, third.id, first.id])
        #expect(store.selectedEntryID == first.id)
    }

    @MainActor
    @Test func restoreWritesAllStoredRepresentations() {
        let store = ClipboardHistoryStore()
        let entry = ClipboardHistoryEntry(items: [
            ClipboardStoredItem(representations: [
                ClipboardRepresentation(type: NSPasteboard.PasteboardType.string.rawValue, data: Data("hello".utf8)),
                ClipboardRepresentation(type: NSPasteboard.PasteboardType.html.rawValue, data: Data("<b>hello</b>".utf8))
            ])
        ])
        let writer = MockPasteboardWriter()

        #expect(store.restore(entry, to: writer))
        #expect(writer.items.count == 1)
        #expect(writer.items.first?.representations.map(\.type) == [
            NSPasteboard.PasteboardType.string.rawValue,
            NSPasteboard.PasteboardType.html.rawValue
        ])
        #expect(writer.items.first?.representations.map(\.data) == [
            Data("hello".utf8),
            Data("<b>hello</b>".utf8)
        ])
    }

    @MainActor
    @Test func longTermStorePersistsEntriesWithTitleAndOriginalPayload() {
        let fileURL = temporaryLongTermStoreURL()
        defer { try? FileManager.default.removeItem(at: fileURL) }

        let store = LongTermClipboardStore(fileURL: fileURL)
        let entry = makeEntry(text: "full copied value", capturedAt: Date(timeIntervalSince1970: 4))

        store.save(entry, title: "Named memory", savedAt: Date(timeIntervalSince1970: 5))

        let reloadedStore = LongTermClipboardStore(fileURL: fileURL)
        let reloadedEntry = reloadedStore.entries.first

        #expect(reloadedStore.entries.count == 1)
        #expect(reloadedEntry?.title == "Named memory")
        #expect(reloadedEntry?.displayTitle == "Named memory")
        #expect(reloadedEntry?.entry.preview.title == "full copied value")
        #expect(reloadedEntry?.entry.items == entry.items)
    }

    @MainActor
    @Test func longTermStoreDeduplicatesByClipboardFingerprint() {
        let fileURL = temporaryLongTermStoreURL()
        defer { try? FileManager.default.removeItem(at: fileURL) }

        let store = LongTermClipboardStore(fileURL: fileURL)
        let entry = makeEntry(text: "same")

        store.save(entry, title: "First title", savedAt: Date(timeIntervalSince1970: 1))
        store.save(entry, title: "Second title", savedAt: Date(timeIntervalSince1970: 2))

        #expect(store.entries.count == 1)
        #expect(store.entries.first?.title == "Second title")
        #expect(store.entries.first?.savedAt == Date(timeIntervalSince1970: 2))
    }

    @MainActor
    @Test func hiddenLongTermEntryPersistsAndNeverShowsValueAsTitle() {
        let fileURL = temporaryLongTermStoreURL()
        defer { try? FileManager.default.removeItem(at: fileURL) }

        let store = LongTermClipboardStore(fileURL: fileURL)
        let saved = store.save(makeEntry(text: "secret-api-key"), title: "")

        #expect(saved.displayTitle == "secret-api-key")

        store.setHidden(true, for: saved)

        let reloadedStore = LongTermClipboardStore(fileURL: fileURL)
        let hidden = reloadedStore.entries.first

        #expect(hidden?.isHidden == true)
        #expect(hidden?.displayTitle == LongTermClipboardEntry.hiddenPlaceholderTitle)
        #expect(hidden?.entry.items == saved.entry.items)

        if let hidden {
            reloadedStore.updateTitle(for: hidden, title: "  Prod key  ")
        }

        #expect(reloadedStore.entries.first?.displayTitle == "Prod key")
        #expect(reloadedStore.entries.first?.isHidden == true)
    }

    @Test func updateVersionComparisonTreatsMissingPartsAsZero() {
        #expect(UpdateService.compareVersions("1.0", "1.0.0") == .orderedSame)
        #expect(UpdateService.compareVersions("1.0.1", "1.0") == .orderedDescending)
        #expect(UpdateService.compareVersions("1.2", "1.10") == .orderedAscending)
        #expect(UpdateService.compareVersions("2.0", "1.9.9") == .orderedDescending)
    }

    @Test func authenticatorGeneratesStandardTOTPCodes() throws {
        let secret = try #require(TOTP.decodeSecret("GEZD GNBV-GY3T QOJQ GEZDGNBVGY3TQOJQ"))
        #expect(secret == Data("12345678901234567890".utf8))
        #expect(TOTP.code(secret: secret, at: Date(timeIntervalSince1970: 59)) == "287082")
        #expect(TOTP.code(secret: secret, at: Date(timeIntervalSince1970: 1_111_111_109)) == "081804")
        #expect(TOTP.decodeSecret("my======") == Data("f".utf8))
        #expect(TOTP.decodeSecret("MZ======") == nil)
        #expect(TOTP.decodeSecret("M=Y=====") == nil)
    }

    @Test func authenticatorCountdownResetsWhenCodeChanges() {
        let before = Date(timeIntervalSince1970: 59.5)
        let after = Date(timeIntervalSince1970: 60)
        let secret = Data("12345678901234567890".utf8)

        #expect(TOTP.timeRemaining(at: before) == 0.5)
        #expect(TOTP.timeRemaining(at: after) == 30)
        #expect(TOTP.timeStep(at: before) == 1)
        #expect(TOTP.timeStep(at: after) == 2)
        #expect(TOTP.code(secret: secret, at: before) != TOTP.code(secret: secret, at: after))
    }

    @Test func authenticatorReadsGoogleTransferQRImage() throws {
        let secret = Data("12345678901234567890".utf8)
        let account = Data([10, UInt8(secret.count)]) + secret
            + Data([18, 4]) + Data("demo".utf8)
            + Data([26, 4]) + Data("Test".utf8)
            + Data([32, 1, 40, 1, 48, 2])
        let hotp = Data(account.dropLast()) + Data([1])
        let payload = Data([10, UInt8(account.count)]) + account
            + Data([10, UInt8(hotp.count)]) + hotp
            + Data([16, 1, 24, 2, 32, 1, 40, 42])
        var url = URLComponents()
        url.scheme = "otpauth-migration"
        url.host = "offline"
        url.queryItems = [URLQueryItem(name: "data", value: payload.base64EncodedString())]
        let message = try #require(url.string)

        let generator = try #require(CIFilter(name: "CIQRCodeGenerator"))
        generator.setValue(Data(message.utf8), forKey: "inputMessage")
        let qr = try #require(generator.outputImage).transformed(by: CGAffineTransform(scaleX: 8, y: 8))
        let frame = qr.extent.insetBy(dx: -24, dy: -24)
        let image = qr.composited(over: CIImage(color: .white).cropped(to: frame))
        let rendered = try #require(CIContext().createCGImage(image, from: frame))
        let png = try #require(NSBitmapImageRep(cgImage: rendered).representation(using: .png, properties: [:]))
        let messages = try AuthenticatorQR.messages(in: png)
        #expect(messages == [message])

        let part = try AuthenticatorQR.parse(try #require(messages.first))
        #expect(part.batchID == 42)
        #expect(part.count == 2)
        #expect(part.index == 1)
        #expect(part.unsupportedCount == 1)
        #expect(part.entries.map(\.name) == ["Test - demo"])
        #expect(part.entries.first?.secret == secret)
        #expect(throws: AuthenticatorQR.Failure.self) {
            try AuthenticatorQR.parse("otpauth-migration://offline?data=Cv8%3D")
        }
    }

    @Test func authenticatorAcceptsNewerGoogleTransferEncoding() throws {
        let secret = Data([0xFB, 0xFF, 0x10, 0x21, 0x63, 0xFC])
        let account = Data([10, UInt8(secret.count)]) + secret + Data([18, 1, 65, 32, 1, 40, 1, 48, 2])
        let body = Data([10, UInt8(account.count)]) + account
        let payload = body + Data([16, 2, 24, 0])
        let encoded = payload.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        #expect(encoded.contains("-") || encoded.contains("_"))
        #expect(encoded.utf8.count % 4 != 0)

        let newer = try AuthenticatorQR.parse("otpauth-migration://offline?data=\(encoded)")
        #expect(newer.count == 1)
        #expect(newer.index == 0)
        #expect(newer.entries.first?.secret == secret)

        let defaultVersion = try AuthenticatorQR.parse("otpauth-migration://offline?data=\(body.base64EncodedString())")
        #expect(defaultVersion.entries.first?.name == "A")
    }

    @MainActor
    @Test func authPickerAccountsCarryOnlyMetadataAndSkipEmptyTabs() {
        let state = ClipboardPastePickerState()
        let account = AuthenticatorAccount(id: UUID(), name: "Example")
        state.show(recent: [makeEntry(text: "Recent value")], saved: [], accounts: [account])
        state.moveTab(by: -1)
        #expect(state.selectedTab == .authCodes)
        #expect(state.selectedCandidate?.authAccountID == account.id)
        #expect(state.selectedCandidate?.title == "Example")
        #expect(state.selectedCandidate?.items.isEmpty == true)

        state.show(recent: [], saved: [], accounts: [account])
        #expect(state.selectedTab == .authCodes)
    }

    @MainActor
    @Test func authPickerReopensOnAuthCodesWithCurrentAccounts() {
        let state = ClipboardPastePickerState()
        let recent = [makeEntry(text: "Recent value")]
        let original = AuthenticatorAccount(id: UUID(), name: "Original")
        let imported = AuthenticatorAccount(id: UUID(), name: "Imported")

        state.show(recent: recent, saved: [], accounts: [original])
        state.moveTab(by: -1)
        state.hide()
        state.show(recent: recent, saved: [], accounts: [original, imported])

        #expect(state.selectedTab == .authCodes)
        #expect(state.visibleCandidates.map(\.title) == ["Original", "Imported"])
        state.moveSelection(by: 1)
        #expect(state.selectedCandidate?.authAccountID == imported.id)

        state.hide()
        state.show(recent: recent, saved: [], accounts: [])
        #expect(state.selectedTab == .recent)
    }

    @MainActor
    @Test func authPasteboardCodesStayOutOfHistoryAndPreserveNewCopies() {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let pasteboard = SystemPasteboard(board)
        let previous = makeEntry(text: "Previous").items
        #expect(pasteboard.writeStoredItems(previous))
        #expect(pasteboard.writeAuthCode("123456"))
        let authChangeCount = pasteboard.changeCount
        #expect(board.string(forType: .string) == "123456")
        #expect(pasteboard.readStoredItems().isEmpty)
        pasteboard.restore(previous, ifUnchangedSince: authChangeCount)
        #expect(board.string(forType: .string) == "Previous")

        #expect(pasteboard.writeAuthCode("123456"))
        let secondAuthChangeCount = pasteboard.changeCount
        #expect(pasteboard.writeStoredItems(makeEntry(text: "New copy").items))
        pasteboard.restore(previous, ifUnchangedSince: secondAuthChangeCount)
        #expect(board.string(forType: .string) == "New copy")
    }

    @Test func updateParsesReleaseAssetsFromGitHub() throws {
        let json = """
        {
          "tag_name": "v1.2.0",
          "html_url": "https://github.com/NgDinhKhiem/MacOSUtilities/releases/tag/v1.2.0",
          "assets": [
            {"name": "MacOSUtilities-1.2.0.sha256", "browser_download_url": "https://github.com/NgDinhKhiem/MacOSUtilities/releases/download/v1.2.0/MacOSUtilities-1.2.0.sha256"},
            {"name": "MacOSUtilities-1.2.0.dmg", "browser_download_url": "https://github.com/NgDinhKhiem/MacOSUtilities/releases/download/v1.2.0/MacOSUtilities-1.2.0.dmg"}
          ]
        }
        """

        let release = try UpdateService.parseRelease(Data(json.utf8))

        #expect(release.version == "1.2.0")
        #expect(release.dmgURL.lastPathComponent == "MacOSUtilities-1.2.0.dmg")
        #expect(release.checksumURL?.lastPathComponent == "MacOSUtilities-1.2.0.sha256")
    }

    @Test func updateRejectsDownloadsHostedOutsideGitHub() {
        let json = """
        {
          "tag_name": "v9.0",
          "html_url": "https://github.com/NgDinhKhiem/MacOSUtilities/releases/tag/v9.0",
          "assets": [
            {"name": "MacOSUtilities-9.0.dmg", "browser_download_url": "http://evil.example.com/MacOSUtilities-9.0.dmg"}
          ]
        }
        """

        #expect(throws: UpdateError.self) {
            try UpdateService.parseRelease(Data(json.utf8))
        }
    }

    @Test func updateMatchesChecksumToVersionedDMG() throws {
        let download = "https://github.com/NgDinhKhiem/MacOSUtilities/releases/download/v1.0.0"
        let json = """
        {
          "tag_name": "v1.0.0",
          "html_url": "https://github.com/NgDinhKhiem/MacOSUtilities/releases/tag/v1.0.0",
          "assets": [
            {"name": "MacOSUtilities-9.0.dmg", "browser_download_url": "\(download)/MacOSUtilities-9.0.dmg"},
            {"name": "MacOSUtilities-9.0.sha256", "browser_download_url": "\(download)/MacOSUtilities-9.0.sha256"},
            {"name": "MacOSUtilities-1.0.dmg", "browser_download_url": "\(download)/MacOSUtilities-1.0.dmg"},
            {"name": "MacOSUtilities-1.0.sha256", "browser_download_url": "\(download)/MacOSUtilities-1.0.sha256"}
          ]
        }
        """

        let release = try UpdateService.parseRelease(Data(json.utf8))
        #expect(release.dmgURL.lastPathComponent == "MacOSUtilities-1.0.dmg")
        #expect(release.checksumURL?.lastPathComponent == "MacOSUtilities-1.0.sha256")

        let missingChecksum = json.replacingOccurrences(of: "MacOSUtilities-1.0.sha256", with: "unrelated.sha256")
        let manualRelease = try UpdateService.parseRelease(Data(missingChecksum.utf8))
        #expect(manualRelease.checksumURL == nil)
    }

    @Test func updateReadsShasumOutput() {
        let hash = String(repeating: "aB", count: 32)

        #expect(UpdateService.parseChecksum("\(hash)  /path/MacOSUtilities-1.0.dmg\n") == hash.lowercased())
        #expect(UpdateService.parseChecksum("not-a-hash file") == nil)
        #expect(UpdateService.parseChecksum("") == nil)
    }

    @Test func updateRefusesToReplaceDevelopmentBuilds() {
        let url = URL(fileURLWithPath: "/Users/me/Library/Developer/Xcode/DerivedData/X/Build/Products/Debug/MacOSUtilities.app")

        #expect(UpdateService.installBlocker(for: url) != nil)
    }

    @Test func maskedValueRevealsFirstThreeCharactersWithFixedMask() {
        #expect(makeEntry(text: "secret-api-key").preview.maskedValue == "sec••••••••")
        #expect(makeEntry(text: "a much longer secret value").preview.maskedValue == "a m••••••••")
        // Short values reveal at most half, so the whole value never shows.
        #expect(makeEntry(text: "abcd").preview.maskedValue == "ab••••••••")
        #expect(makeEntry(text: "ab").preview.maskedValue == "a••••••••")
        #expect(makeEntry(text: "x").preview.maskedValue == "••••••••")
        #expect(ClipboardPreview.image(width: 10, height: 10).maskedValue == "••••••••")
    }

    @MainActor
    @Test func resavingHiddenEntryKeepsItHidden() {
        let fileURL = temporaryLongTermStoreURL()
        defer { try? FileManager.default.removeItem(at: fileURL) }

        let store = LongTermClipboardStore(fileURL: fileURL)
        let entry = makeEntry(text: "secret")
        let saved = store.save(entry, title: "Token")
        store.setHidden(true, for: saved)

        store.save(entry, title: "Token again")

        #expect(store.entries.count == 1)
        #expect(store.entries.first?.isHidden == true)
    }

    @Test func longTermEntryDecodesFilesWrittenBeforeHidingExisted() throws {
        let original = LongTermClipboardEntry(title: "Old", entry: makeEntry(text: "value"))
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        var json = try #require(
            JSONSerialization.jsonObject(with: encoder.encode(original)) as? [String: Any]
        )
        json.removeValue(forKey: "isHidden")

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let decoded = try decoder.decode(
            LongTermClipboardEntry.self,
            from: JSONSerialization.data(withJSONObject: json)
        )

        #expect(decoded.isHidden == false)
        #expect(decoded.title == "Old")
    }

    @MainActor
    @Test func pastePickerHidesThumbnailAndTitleOfHiddenSavedEntry() {
        let state = ClipboardPastePickerState()
        let hidden = LongTermClipboardEntry(
            title: "",
            entry: makeEntry(text: "secret value"),
            isHidden: true
        )

        state.show(recent: [], saved: [hidden])

        #expect(state.selectedTab == .saved)
        #expect(state.selectedCandidate?.isHidden == true)
        #expect(state.selectedCandidate?.title == LongTermClipboardEntry.hiddenPlaceholderTitle)
        #expect(state.selectedCandidate?.thumbnailImage == nil)
        #expect(state.selectedCandidate?.items == hidden.entry.items)
    }

    @MainActor
    @Test func pastePickerStartsEachShowAtFirstItemWithNewSession() {
        let state = ClipboardPastePickerState()
        let entries = [makeEntry(text: "a"), makeEntry(text: "b"), makeEntry(text: "c")]

        state.show(recent: entries, saved: [])
        let firstSession = state.sessionID
        state.moveSelection(by: 2)
        #expect(state.selectedCandidate?.title == "c")

        state.hide()
        state.show(recent: entries, saved: [])

        #expect(state.sessionID != firstSession)
        #expect(state.selectedCandidate?.title == "a")
    }

    @MainActor
    @Test func longTermMovePersistsManualOrder() {
        let fileURL = temporaryLongTermStoreURL()
        defer { try? FileManager.default.removeItem(at: fileURL) }

        let store = LongTermClipboardStore(fileURL: fileURL)
        let first = store.save(makeEntry(text: "first"), title: "First")
        let second = store.save(makeEntry(text: "second"), title: "Second")
        let third = store.save(makeEntry(text: "third"), title: "Third")

        store.move(third, to: 2)

        let reloadedStore = LongTermClipboardStore(fileURL: fileURL)

        #expect(store.entries.map(\.id) == [second.id, first.id, third.id])
        #expect(reloadedStore.entries.map(\.id) == [second.id, first.id, third.id])
    }

    @MainActor
    @Test func movingToLongTermRemovesSessionHistoryEntry() {
        let fileURL = temporaryLongTermStoreURL()
        defer { try? FileManager.default.removeItem(at: fileURL) }

        let historyStore = ClipboardHistoryStore()
        let longTermStore = LongTermClipboardStore(fileURL: fileURL)
        let entry = makeEntry(text: "keep this")
        historyStore.add(entry)

        longTermStore.save(entry, title: "Important")
        historyStore.delete(entry)

        #expect(historyStore.entries.isEmpty)
        #expect(longTermStore.entries.count == 1)
        #expect(longTermStore.entries.first?.displayTitle == "Important")
    }

    @MainActor
    @Test func holdToPastePickerSeparatesTabsAndTracksSelectedItem() {
        let state = ClipboardPastePickerState()
        let recent = makeEntry(text: "Recent value")
        let savedEntry = LongTermClipboardEntry(
            title: "Saved value",
            entry: makeEntry(text: "Original saved value")
        )

        state.show(recent: [recent], saved: [savedEntry])

        #expect(state.selectedTab == .recent)
        #expect(state.recentCandidates.count == 1)
        #expect(state.savedCandidates.count == 1)
        #expect(state.selectedCandidate?.title == "Recent value")
        #expect(state.selectedCandidateID == state.recentCandidates.first?.id)

        state.moveSelection(by: 1)

        #expect(state.selectedCandidate?.title == "Recent value")

        state.moveTab(by: 1)

        #expect(state.selectedCandidate?.title == "Saved value")
        #expect(state.selectedCandidateID == state.savedCandidates.first?.id)
        #expect(state.selectedCandidate?.items == savedEntry.entry.items)
    }

    @MainActor
    @Test func longTermRestoreWritesOriginalStoredRepresentations() {
        let fileURL = temporaryLongTermStoreURL()
        defer { try? FileManager.default.removeItem(at: fileURL) }

        let store = LongTermClipboardStore(fileURL: fileURL)
        let entry = ClipboardHistoryEntry(items: [
            ClipboardStoredItem(representations: [
                ClipboardRepresentation(type: NSPasteboard.PasteboardType.string.rawValue, data: Data("hello".utf8)),
                ClipboardRepresentation(type: NSPasteboard.PasteboardType.rtf.rawValue, data: Data("{\\rtf1 hello}".utf8))
            ])
        ])
        let longTermEntry = store.save(entry, title: "RTF sample")
        let writer = MockPasteboardWriter()

        #expect(store.restore(longTermEntry, to: writer))
        #expect(writer.items == entry.items)
    }

    @Test func screenshotSelectionNormalizesDraggedCoordinates() {
        let rect = CGRect(x: 120, y: 90, width: -44, height: -28).normalizedForScreenshot

        #expect(rect.origin == CGPoint(x: 76, y: 62))
        #expect(rect.size == CGSize(width: 44, height: 28))
    }

    @MainActor
    @Test func screenshotSessionExportsStoredAndDraftAnnotations() {
        let session = ScreenshotCaptureSession(
            image: NSImage(size: CGSize(width: 100, height: 80)),
            screenFrame: NSRect(x: 0, y: 0, width: 100, height: 80),
            pixelWidth: 200
        )
        let stored = ScreenshotAnnotation(
            kind: .rectangle,
            points: [CGPoint(x: 10, y: 10), CGPoint(x: 40, y: 30)],
            color: .orange
        )
        let draft = ScreenshotAnnotation(
            kind: .arrow,
            points: [CGPoint(x: 30, y: 25), CGPoint(x: 70, y: 55)],
            color: .red
        )

        session.annotations = [stored]
        session.draftAnnotation = draft

        #expect(session.pixelScale == 2)
        #expect(session.exportAnnotations.map(\.id) == [stored.id, draft.id])
    }

    @MainActor
    @Test func screenshotSessionDoesNotExportDuplicateDraftAnnotations() {
        let session = ScreenshotCaptureSession(
            image: NSImage(size: CGSize(width: 100, height: 80)),
            screenFrame: NSRect(x: 0, y: 0, width: 100, height: 80),
            pixelWidth: 100
        )
        let annotation = ScreenshotAnnotation(
            kind: .rectangle,
            points: [CGPoint(x: 10, y: 10), CGPoint(x: 40, y: 30)],
            color: .orange
        )

        session.annotations = [annotation]
        session.draftAnnotation = annotation

        #expect(session.exportAnnotations.map(\.id) == [annotation.id])
    }

    @Test func screenshotTextSizeClampsToSupportedRange() {
        #expect(ScreenshotAnnotation.clampedTextSize(2) == ScreenshotAnnotation.minTextSize)
        #expect(ScreenshotAnnotation.clampedTextSize(500) == ScreenshotAnnotation.maxTextSize)
        #expect(ScreenshotAnnotation.clampedTextSize(24) == 24)
    }

    @Test func screenshotTextBoundsUseMeasuredFontMetrics() {
        let annotation = ScreenshotAnnotation(
            kind: .text,
            points: [CGPoint(x: 18, y: 24)],
            color: .orange,
            text: "Hello\nWorld",
            textSize: 22,
            textFont: .mono
        )

        let bounds = annotation.approximateBounds

        #expect(bounds?.origin == CGPoint(x: 18, y: 24))
        #expect((bounds?.width ?? 0) > 0)
        #expect((bounds?.width ?? 0) <= ScreenshotAnnotation.maxTextWidth)
        #expect((bounds?.height ?? 0) > ScreenshotTextMetrics.minimumEditorSize.height)
    }

    @Test func screenshotTextBoundsDoNotUseEditorMinimumHeight() {
        let annotation = ScreenshotAnnotation(
            kind: .text,
            points: [CGPoint(x: 18, y: 24)],
            color: .orange,
            text: "One line",
            textSize: 18,
            textFont: .system
        )

        let bounds = annotation.approximateBounds
        let editorSize = ScreenshotTextMetrics.editorSize(
            for: annotation.text,
            textSize: annotation.textSize,
            textFont: annotation.textFont
        )

        #expect((bounds?.height ?? 0) < editorSize.height)
    }

    @Test func screenshotTextEditorSizeClampsToMaximumWidth() {
        let size = ScreenshotTextMetrics.editorSize(
            for: String(repeating: "wide ", count: 80),
            textSize: 20,
            textFont: .system,
            maxWidth: 180
        )

        #expect(size.width <= 180)
        #expect(size.height > ScreenshotTextMetrics.minimumEditorSize.height)
    }

    @Test func screenshotMarkupPaletteOffersExpandedColorChoices() {
        #expect(ScreenshotMarkupColor.allCases == [
            .orange,
            .white,
            .black,
            .red,
            .yellow,
            .green,
            .blue,
            .purple
        ])
    }

    @Test func lidSleepSettingParserReadsLivePmsetOutput() {
        #expect(
            LidSleepOverrideService.sleepDisabledSetting(
                from: "System-wide power settings:\n SleepDisabled        1\n"
            ) == true
        )
        #expect(
            LidSleepOverrideService.sleepDisabledSetting(
                from: "System-wide power settings:\n SleepDisabled        0\n"
            ) == false
        )
        #expect(LidSleepOverrideService.sleepDisabledSetting(from: "No matching setting") == nil)
    }

    @Test func screenshotCommandPolicyCancelsTextBeforeDiscardingSession() {
        #expect(ScreenshotSessionCommandPolicy.escape(activeTextEdit: true) == .cancelActiveText)
        #expect(ScreenshotSessionCommandPolicy.escape(activeTextEdit: false) == .discard)
    }

    @Test func screenshotCommandPolicyKeepsPlainReturnInsideTextEditor() {
        #expect(
            ScreenshotSessionCommandPolicy.returnKey(
                activeTextEdit: true,
                commandPressed: false
            ) == .passThrough
        )
        #expect(
            ScreenshotSessionCommandPolicy.returnKey(
                activeTextEdit: true,
                commandPressed: true
            ) == .confirmCopy
        )
        #expect(
            ScreenshotSessionCommandPolicy.returnKey(
                activeTextEdit: false,
                commandPressed: false
            ) == .confirmCopy
        )
    }

    @Test func screenshotCommandPolicyUsesCommandShortcutsForCaptureActions() {
        #expect(ScreenshotSessionCommandPolicy.copyShortcut() == .confirmCopy)
        #expect(ScreenshotSessionCommandPolicy.selectAllShortcut(activeTextEdit: false) == .selectFullScreen)
        #expect(ScreenshotSessionCommandPolicy.selectAllShortcut(activeTextEdit: true) == .passThrough)
    }

    @Test func screenshotCommandPolicyCommitsTextBeforeToolSwitch() {
        #expect(ScreenshotSessionCommandPolicy.shouldCommitTextBeforeToolSwitch(activeTextEdit: true))
        #expect(!ScreenshotSessionCommandPolicy.shouldCommitTextBeforeToolSwitch(activeTextEdit: false))
    }

    @MainActor
    @Test func screenshotSessionExportsOnlyTextDraftsWithContent() {
        let session = ScreenshotCaptureSession(
            image: NSImage(size: CGSize(width: 100, height: 80)),
            screenFrame: NSRect(x: 0, y: 0, width: 100, height: 80),
            pixelWidth: 100
        )
        let emptyText = ScreenshotAnnotation(
            kind: .text,
            points: [CGPoint(x: 20, y: 20)],
            color: .white,
            text: "   "
        )
        let visibleText = ScreenshotAnnotation(
            kind: .text,
            points: [CGPoint(x: 20, y: 20)],
            color: .white,
            text: "Label"
        )

        session.draftAnnotation = emptyText
        #expect(session.exportAnnotations.isEmpty)

        session.draftAnnotation = visibleText
        #expect(session.exportAnnotations.map(\.id) == [visibleText.id])
    }

    @MainActor
    @Test func screenshotSessionCanSelectFullScreen() {
        let session = ScreenshotCaptureSession(
            image: NSImage(size: CGSize(width: 320, height: 200)),
            screenFrame: NSRect(x: 50, y: 80, width: 320, height: 200),
            pixelWidth: 640
        )
        session.selection = CGRect(x: 20, y: 30, width: 60, height: 70)
        session.selectedTool = .rectangle
        session.selectedAnnotationID = UUID()

        session.selectFullScreen()

        #expect(session.selection == CGRect(x: 0, y: 0, width: 320, height: 200))
        #expect(session.selectedTool == .select)
        #expect(session.selectedAnnotationID == nil)
    }

    @Test func captureHotKeyUsesFlameshotStylePreset() {
        let preset = CaptureHotKeyPreset.commandShiftX

        #expect(preset.displayName == "Command-Shift-X")
        #expect(preset.carbonKeyCode == UInt32(kVK_ANSI_X))
        #expect(preset.carbonModifiers == UInt32(cmdKey) | UInt32(shiftKey))
    }

    @Test func clipboardHistoryHotKeyUsesCommandShiftC() {
        let preset = HotKeyPreset.commandShiftC

        #expect(preset.displayName == "Command-Shift-C")
        #expect(preset.carbonKeyCode == UInt32(kVK_ANSI_C))
        #expect(preset.carbonModifiers == UInt32(cmdKey) | UInt32(shiftKey))
    }

    @MainActor
    @Test func keepAwakeStartsAndTakesBothAssertions() {
        let assertions = MockKeepAwakeAssertionManager()
        let service = KeepAwakeService(assertionManager: assertions)

        #expect(service.start())
        #expect(service.isActive)
        #expect(assertions.createdTypes.count == 2)

        // Starting again must not stack assertions.
        #expect(service.start())
        #expect(assertions.createdTypes.count == 2)
    }

    @MainActor
    @Test func keepAwakeReleasesBothAssertionsWhenStopped() {
        let assertions = MockKeepAwakeAssertionManager()
        let service = KeepAwakeService(assertionManager: assertions)

        #expect(service.start())
        #expect(service.isActive)
        #expect(assertions.createdTypes.count == 2)

        service.stop()

        #expect(!service.isActive)
        #expect(assertions.releasedIdentifiers.count == 2)
    }

    private func makeEntry(text: String, capturedAt: Date = Date()) -> ClipboardHistoryEntry {
        ClipboardHistoryEntry(capturedAt: capturedAt, items: [
            ClipboardStoredItem(representations: [
                ClipboardRepresentation(type: NSPasteboard.PasteboardType.string.rawValue, data: Data(text.utf8))
            ])
        ])
    }

    private func temporaryLongTermStoreURL() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
            .appendingPathExtension("json")
    }

}

@MainActor
private final class MockPasteboardWriter: PasteboardWriting {
    private(set) var items: [ClipboardStoredItem] = []

    func writeStoredItems(_ items: [ClipboardStoredItem]) -> Bool {
        self.items = items
        return true
    }
}

private final class MockKeepAwakeAssertionManager: KeepAwakeAssertionManaging {
    private(set) var createdTypes: [CFString] = []
    private(set) var releasedIdentifiers: [IOPMAssertionID] = []
    private var nextIdentifier: IOPMAssertionID = 1

    func createAssertion(type: CFString, name: CFString, identifier: inout IOPMAssertionID) -> IOReturn {
        createdTypes.append(type)
        identifier = nextIdentifier
        nextIdentifier += 1
        return kIOReturnSuccess
    }

    func releaseAssertion(_ identifier: IOPMAssertionID) -> IOReturn {
        releasedIdentifiers.append(identifier)
        return kIOReturnSuccess
    }
}
