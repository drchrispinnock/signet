import SwiftUI

/// Names a new wallet and picks its key type, then generates and stores the key.
struct CreateWalletSheet: View {
    @Bindable var model: WalletViewModel
    @Environment(\.dismiss) private var dismiss

    @State private var alias: String
    @State private var scheme: AddressScheme = .tz1
    @State private var encrypt: Bool
    @State private var password = ""
    @State private var confirmPassword = ""
    @State private var errorMessage: String?
    @FocusState private var aliasFocused: Bool
    /// Whether the network has stateful accounts (asked when the sheet opens), and whether the
    /// new account is to be one: a tza account with an ML-DSA-44 `default` key.
    @State private var offersStateful = false
    @State private var stateful = false
    @State private var creatingStateful = false

    init(model: WalletViewModel) {
        self.model = model
        // Real money defaults to encrypted; testnets default to convenience.
        _encrypt = State(initialValue: model.network.isMainnet)
        _alias = State(initialValue: model.suggestedAlias())
    }

    private var trimmedAlias: String { alias.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var passwordProblem: String? {
        guard encrypt else { return nil }
        if password.count < WalletViewModel.minimumPassphraseLength { return "Use at least \(WalletViewModel.minimumPassphraseLength) characters." }
        if password != confirmPassword { return "The passwords do not match." }
        return nil
    }
    private var canCreate: Bool { !trimmedAlias.isEmpty && (stateful || scheme.canCreateAccount) && !model.isCreatingWallet && !creatingStateful && passwordProblem == nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Create account")
                .font(.title2.weight(.semibold))

            Form {
                TextField("Name", text: $alias, prompt: Text("My Account"))
                    .focused($aliasFocused)
                    .onSubmit { if canCreate { create() } }

                if offersStateful {
                    Picker("Kind", selection: $stateful) {
                        Text("Account (tz1 to tz4)").tag(false)
                        Text("Stateful account (tza, post-quantum)").tag(true)
                    }
                }
                if stateful {
                    Label("A stateful account's address comes from its keyring, not from a key. It starts with one ML-DSA-44 key named “default” and a rescue key. Fund it, then set it up from the dashboard: its first operation creates it on chain, paid from its own tez. Add other keys later with Keys….", systemImage: "key.horizontal")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                } else {
                    Picker("Key type", selection: $scheme) {
                        ForEach(AddressScheme.allCases.filter(\.canCreateAccount), id: \.self) { option in
                            Text(option == .tz1 ? "\(option.rawValue) · \(option.displayName) (recommended)" : "\(option.rawValue) · \(option.displayName)").tag(option)
                        }
                    }
                }

                Toggle("Encrypt with a password", isOn: $encrypt)
                if encrypt {
                    SecureField("Password", text: $password)
                    SecureField("Confirm password", text: $confirmPassword)
                    if let passwordProblem, !password.isEmpty {
                        Text(passwordProblem).font(.callout).foregroundStyle(.secondary)
                    }
                    Text(stateful
                         ? "The password protects the “default” key, asked every time it signs, and the rescue key. It cannot be recovered; if you lose it the keys are lost."
                         : "You will be asked for this password every time the key signs. It cannot be recovered; if you lose it the key is lost.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                } else {
                    Label("Unencrypted keys are stored on disk unprotected. Anyone who can read ~/.signet can spend from this account.", systemImage: "exclamationmark.triangle")
                        .font(.callout)
                        .foregroundStyle(.orange)
                }
                Text("The key is saved to ~/.signet in octez-client's format, so octez-client can use it too.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            .formStyle(.grouped)
            .scrollDisabled(true)

            if let errorMessage {
                Text(errorMessage)
                    .font(.callout)
                    .foregroundStyle(.red)
            }

            HStack {
                if model.isCreatingWallet || creatingStateful {
                    ProgressView().controlSize(.small)
                    Text(creatingStateful ? "Generating keys…" : "Generating key…").font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Create", action: create)
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
                    .disabled(!canCreate)
            }
        }
        .padding(20)
        .frame(width: 480)
        .onAppear { aliasFocused = true }
        .task { offersStateful = await model.networkHasStatefulAccounts() }
    }

    private func create() {
        errorMessage = nil
        Task {
            do {
                if stateful {
                    creatingStateful = true
                    defer { creatingStateful = false }
                    try await model.createTzaAccount(alias: trimmedAlias, passphrase: encrypt ? password : nil)
                    dismiss()
                    return
                }
                try await model.createWallet(alias: trimmedAlias, scheme: scheme, passphrase: encrypt ? password : nil)
                dismiss()
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }
}

#Preview {
    CreateWalletSheet(model: .preview())
}
