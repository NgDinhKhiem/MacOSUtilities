import AppKit
import AVFoundation
import SwiftUI
import UniformTypeIdentifiers

struct AuthenticatorSettingsView: View {
    @ObservedObject var store: AuthenticatorStore = .shared
    @State private var isVisible = false
    @State private var accountName = ""
    @State private var setupKey = ""
    @State private var showsManualEntry = false
    @State private var accountToRemove: AuthenticatorAccount?
    @State private var scanCamera = false
    @State private var chooseImage = false
    @State private var isReadingImage = false
    @State private var imageTask: Task<Void, Never>?
    @State private var transferParts: [Int: AuthenticatorQR.Part] = [:]
    @State private var pendingEntries: [AuthenticatorImportEntry] = []
    @State private var importMessage: String?
    @State private var loadedCodeRequest: CodeRequest?
    @State private var visibleCodes: [UUID: String] = [:]
    @State private var copiedAccountID: UUID?
    @State private var copiedAt = Date.distantPast

    private struct CodeRequest: Equatable {
        let step: UInt64?
        let accountIDs: [UUID]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            accountsSection
            Divider()
            qrImport
            manualEntry

            if let error = store.errorMessage {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onAppear {
            isVisible = true
            store.refresh()
        }
        .onDisappear {
            isVisible = false
            clearDraft()
            loadedCodeRequest = nil
            visibleCodes = [:]
            copiedAccountID = nil
        }
        .fileImporter(isPresented: $chooseImage, allowedContentTypes: [.image]) { result in
            guard isVisible else { return }
            switch result {
            case .success(let url):
                readImage {
                    let hasAccess = url.startAccessingSecurityScopedResource()
                    defer { if hasAccess { url.stopAccessingSecurityScopedResource() } }
                    return try Data(contentsOf: url, options: .mappedIfSafe)
                }
            case .failure:
                importMessage = "Could not open the selected image."
            }
        }
        .confirmationDialog(
            "Remove authenticator account?",
            isPresented: Binding(
                get: { accountToRemove != nil },
                set: { if !$0 { accountToRemove = nil } }
            ),
            presenting: accountToRemove
        ) { account in
            Button("Remove \(account.name)", role: .destructive) {
                store.remove(account)
            }
        }
    }

    private var accountsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Your accounts")
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                Label("Hold \u{2318}\u{21E7}V to paste", systemImage: "keyboard")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("Hold Command Shift V to paste")
            }

            if store.accounts.isEmpty {
                Label("Add an account to paste its verification code.", systemImage: "key")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 4)
            } else {
                TimelineView(.periodic(from: .now, by: 1)) { timeline in
                    let date = timeline.date
                    let request = CodeRequest(step: TOTP.timeStep(at: date), accountIDs: store.accounts.map(\.id))
                    VStack(spacing: 4) {
                        ForEach(store.accounts) { account in
                            let code = loadedCodeRequest == request ? visibleCodes[account.id] : nil
                            accountRow(account, code: code, date: date)
                        }
                    }
                    .task(id: request) {
                        guard !Task.isCancelled, loadedCodeRequest != request else { return }
                        visibleCodes = Dictionary(uniqueKeysWithValues: request.accountIDs.compactMap { id in
                            store.code(for: id, at: date).map { (id, $0) }
                        })
                        loadedCodeRequest = request
                    }
                }
            }
        }
    }

    private func accountRow(_ account: AuthenticatorAccount, code: String?, date: Date) -> some View {
        let seconds = Int(ceil(TOTP.timeRemaining(at: date)))
        let wasCopied = copiedAccountID == account.id && date.timeIntervalSince(copiedAt) < 2

        return HStack(spacing: 10) {
            Image(systemName: "key.fill")
                .foregroundStyle(.teal)
                .frame(width: 28, height: 28)
                .background(.teal.opacity(0.13), in: RoundedRectangle(cornerRadius: 7))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(account.name)
                    .font(.callout.weight(.medium))
                    .lineLimit(2)
                if let code {
                    HStack(spacing: 8) {
                        Text(code)
                            .font(.system(.title3, design: .monospaced).weight(.semibold))
                            .accessibilityLabel("Verification code \(code.map(String.init).joined(separator: " "))")
                        Text("\(seconds)s")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(seconds <= 5 ? Color.orange : Color.secondary)
                            .accessibilityLabel("Expires in \(seconds) seconds")
                    }
                } else {
                    Text("Code unavailable")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Button {
                copyCode(for: account)
            } label: {
                Label(wasCopied ? "Copied" : "Copy", systemImage: wasCopied ? "checkmark" : "doc.on.doc")
            }
            .buttonStyle(.bordered)
            .help("Copy code for \(account.name)")
            .accessibilityLabel(wasCopied ? "Copied code for \(account.name)" : "Copy code for \(account.name)")
            Button(role: .destructive) {
                accountToRemove = account
            } label: {
                Image(systemName: "trash")
                    .frame(width: 26, height: 26)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .help("Remove \(account.name)")
            .accessibilityLabel("Remove \(account.name)")
        }
        .padding(6)
        .background(.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8))
    }

    private func copyCode(for account: AuthenticatorAccount) {
        let date = Date()
        guard let code = store.code(for: account.id, at: date),
              TOTP.timeStep(at: Date()) == TOTP.timeStep(at: date) else {
            NSSound.beep()
            return
        }

        let pasteboard = SystemPasteboard()
        guard pasteboard.writeAuthCode(code) else {
            NSSound.beep()
            return
        }

        copiedAccountID = account.id
        copiedAt = Date()
        let changeCount = pasteboard.changeCount
        let remaining = TOTP.timeRemaining(at: date) - Date().timeIntervalSince(date)
        DispatchQueue.main.asyncAfter(deadline: .now() + max(0, remaining)) {
            pasteboard.restore([], ifUnchangedSince: changeCount)
        }
    }

    private var manualEntry: some View {
        DisclosureGroup(isExpanded: $showsManualEntry) {
            VStack(alignment: .leading, spacing: 8) {
                TextField("Account name", text: $accountName)
                    .glassInputField(tint: .teal)
                SecureField("Base32 setup key", text: $setupKey)
                    .glassInputField(tint: .teal)
                Button("Add account") {
                    if store.add(name: accountName, secret: setupKey) {
                        showsManualEntry = false
                    }
                }
                .buttonStyle(GlassPillButtonStyle(tint: .teal, isProminent: true))
                .disabled(accountName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || setupKey.isEmpty)
            }
            .padding(.top, 8)
        } label: {
            Label("Enter setup key manually", systemImage: "keyboard")
                .font(.callout)
        }
        .onChange(of: showsManualEntry) { _, isExpanded in
            if !isExpanded {
                accountName = ""
                setupKey = ""
            }
        }
    }

    private var qrImport: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !scanCamera && pendingEntries.isEmpty {
                Text("Import from Google Authenticator")
                    .font(.subheadline.weight(.semibold))
                    .accessibilityAddTraits(.isHeader)
                HStack(spacing: 8) {
                    importAction("Scan QR", symbol: "camera", help: "Scan a transfer QR with the camera", action: openCamera)
                    importAction("Paste image", symbol: "doc.on.clipboard", help: "Read a QR image from the clipboard", action: pasteImage)
                    importAction("Choose file", symbol: "photo", help: "Open an image containing a transfer QR") {
                        chooseImage = true
                    }
                }
                .disabled(isReadingImage)
            }

            if scanCamera {
                AuthenticatorCameraView { result in
                    scanCamera = false
                    switch result {
                    case .success(let message): acceptMessages([message])
                    case .failure(let error): importMessage = error.localizedDescription
                    }
                }
                .frame(height: 148)
                .clipShape(RoundedRectangle(cornerRadius: 8))
                Button("Stop camera") { scanCamera = false }
                    .buttonStyle(.bordered)
            }

            if isReadingImage {
                ProgressView("Reading QR code")
                    .controlSize(.small)
            }
            if let importMessage {
                Text(importMessage)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if !pendingEntries.isEmpty {
                ForEach(pendingEntries.indices, id: \.self) { index in
                    Label(pendingEntries[index].name, systemImage: "key")
                        .font(.callout)
                }
                HStack(spacing: 8) {
                    Button(pendingEntries.count == 1 ? "Import account" : "Import \(pendingEntries.count) accounts",
                           action: saveImportedAccounts)
                        .buttonStyle(GlassPillButtonStyle(tint: .teal, isProminent: true))
                    Button("Cancel", action: resetImport)
                        .buttonStyle(.bordered)
                }
            } else if !transferParts.isEmpty {
                Button("Cancel import", action: resetImport)
                    .buttonStyle(.bordered)
            }
        }
    }

    private func importAction(_ title: String, symbol: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 5) {
                Image(systemName: symbol)
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(.teal)
                Text(title)
                    .font(.caption.weight(.semibold))
            }
            .frame(maxWidth: .infinity, minHeight: 48)
            .contentShape(Rectangle())
        }
        .buttonStyle(.bordered)
        .help(help)
    }

    private func openCamera() {
        importMessage = nil
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            scanCamera = true
        case .notDetermined:
            Task { @MainActor in
                let allowed = await AVCaptureDevice.requestAccess(for: .video)
                guard isVisible else { return }
                scanCamera = allowed
                if !allowed { importMessage = cameraPermissionMessage }
            }
        default:
            importMessage = cameraPermissionMessage
        }
    }

    private var cameraPermissionMessage: String {
        "Allow camera access in System Settings > Privacy & Security > Camera."
    }

    private func pasteImage() {
        let pasteboard = NSPasteboard.general
        if let image = pasteboard.data(forType: .png) ?? pasteboard.data(forType: .tiff) {
            readImage { image }
        } else {
            importMessage = "Copy an image that contains the transfer QR code first."
        }
    }

    private func readImage(_ load: @escaping @Sendable () throws -> Data) {
        imageTask?.cancel()
        isReadingImage = true
        importMessage = nil
        imageTask = Task { @MainActor in
            let result = await Task.detached(priority: .userInitiated) {
                Result { try AuthenticatorQR.messages(in: load()) }
            }.value
            guard !Task.isCancelled else { return }
            isReadingImage = false
            switch result {
            case .success(let messages): acceptMessages(messages)
            case .failure(let error): importMessage = error.localizedDescription
            }
        }
    }

    private func acceptMessages(_ messages: [String]) {
        var parts: [AuthenticatorQR.Part] = []
        var failure: AuthenticatorQR.Failure = .wrongQRType
        for message in messages {
            do {
                parts.append(try AuthenticatorQR.parse(message))
            } catch let error as AuthenticatorQR.Failure {
                if error != .wrongQRType { failure = error }
            } catch {
                failure = .invalidTransfer
            }
        }
        guard !parts.isEmpty else {
            importMessage = failure.localizedDescription
            return
        }
        let batch = transferParts.values.first ?? parts[0]
        guard parts.allSatisfy({ $0.version == batch.version && $0.batchID == batch.batchID && $0.count == batch.count }) else {
            importMessage = AuthenticatorQR.Failure.mixedTransfers.localizedDescription
            return
        }

        for part in parts { transferParts[part.index] = part }
        guard transferParts.count == batch.count else {
            importMessage = "Scanned \(transferParts.count) of \(batch.count) QR codes. Scan or choose the next image."
            return
        }

        let orderedParts = transferParts.values.sorted { $0.index < $1.index }
        pendingEntries = orderedParts.flatMap(\.entries)
        let unsupported = orderedParts.reduce(0) { $0 + $1.unsupportedCount }
        if pendingEntries.isEmpty {
            importMessage = "No supported six-digit TOTP accounts were found."
        } else if unsupported > 0 {
            importMessage = "Review the accounts to import. \(unsupported) unsupported accounts will be skipped."
        } else {
            importMessage = "Review the accounts before saving them to Keychain."
        }
    }

    private func saveImportedAccounts() {
        while let entry = pendingEntries.first {
            guard store.add(entry) else { return }
            pendingEntries.removeFirst()
        }
        resetImport()
        importMessage = "Accounts imported."
    }

    private func resetImport() {
        scanCamera = false
        imageTask?.cancel()
        isReadingImage = false
        transferParts = [:]
        pendingEntries = []
        importMessage = nil
    }

    private func clearDraft() {
        accountName = ""
        setupKey = ""
        resetImport()
    }
}
