import SwiftUI

struct AuthenticatorSettingsView: View {
    @ObservedObject var store: AuthenticatorStore = .shared
    @State private var isExpanded = false
    @State private var accountName = ""
    @State private var setupKey = ""
    @State private var accountToRemove: AuthenticatorAccount?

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

    private func clearDraft() {
        accountName = ""
        setupKey = ""
    }
}
