import AppKit
import AVFoundation
import SwiftUI
import UniformTypeIdentifiers

struct AuthenticatorSettingsView: View {
    @ObservedObject var store: AuthenticatorStore = .shared
    @State private var isExpanded = false
    @State private var accountName = ""
    @State private var setupKey = ""
    @State private var accountToRemove: AuthenticatorAccount?
    @State private var scanCamera = false
    @State private var chooseImage = false
    @State private var isReadingImage = false
    @State private var imageTask: Task<Void, Never>?
    @State private var transferParts: [Int: AuthenticatorQR.Part] = [:]
    @State private var pendingEntries: [AuthenticatorImportEntry] = []
    @State private var importMessage: String?

    var body: some View {
        DisclosureGroup(isExpanded: $isExpanded) {
            VStack(alignment: .leading, spacing: 8) {
                Text("Add a setup key for six-digit codes. Find your accounts in the Auth Codes tab of the paste picker.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                ForEach(store.accounts) { account in
                    HStack {
                        Text(account.name)
                        Spacer()
                        Button(role: .destructive) {
                            accountToRemove = account
                        } label: {
                            Image(systemName: "trash")
                        }
                        .accessibilityLabel("Remove \(account.name)")
                    }
                }

                TextField("Account name", text: $accountName)
                SecureField("Base32 setup key", text: $setupKey)

                Button("Add Account") {
                    if store.add(name: accountName, secret: setupKey) {
                        clearDraft()
                    }
                }
                .disabled(accountName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || setupKey.isEmpty)

                qrImport

                if let error = store.errorMessage {
                    Text(error)
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.top, 6)
        } label: {
            Label("Authenticator Codes", systemImage: "key.fill")
        }
        .onChange(of: isExpanded) { _, expanded in
            if expanded {
                store.refresh()
            } else {
                clearDraft()
            }
        }
        .onDisappear(perform: clearDraft)
        .fileImporter(isPresented: $chooseImage, allowedContentTypes: [.image]) { result in
            guard isExpanded else { return }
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

    private var qrImport: some View {
        VStack(alignment: .leading, spacing: 8) {
            Menu("Import QR Code") {
                Button("Scan with Camera", action: openCamera)
                Button("Paste Image", action: pasteImage)
                Button("Choose Image File...") { chooseImage = true }
            }
            .disabled(isReadingImage || scanCamera || !pendingEntries.isEmpty)

            if scanCamera {
                AuthenticatorCameraView { result in
                    scanCamera = false
                    switch result {
                    case .success(let message): acceptMessages([message])
                    case .failure(let error): importMessage = error.localizedDescription
                    }
                }
                .frame(height: 148)
                .clipped()
                Button("Stop Camera") { scanCamera = false }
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

            ForEach(pendingEntries.indices, id: \.self) { index in
                Label(pendingEntries[index].name, systemImage: "key")
            }
            if !pendingEntries.isEmpty {
                Button("Import \(pendingEntries.count) Accounts", action: saveImportedAccounts)
            }
            if !transferParts.isEmpty {
                Button("Cancel Import", action: resetImport)
            }
        }
    }

    private func openCamera() {
        importMessage = nil
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            scanCamera = true
        case .notDetermined:
            Task { @MainActor in
                let allowed = await AVCaptureDevice.requestAccess(for: .video)
                guard isExpanded else { return }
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
