import SwiftUI

/// The dashboard's notice for a funded tza account that is not set up yet.
struct TzaSetupNotice: View {
    @Bindable var model: WalletViewModel

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "key.horizontal").foregroundStyle(.orange).font(.title3)
            VStack(alignment: .leading, spacing: 6) {
                Text("Not set up yet").font(.callout.weight(.medium))
                Text("This stateful account's first operation creates it on chain with its keyring and rescue key. Until then it can receive tez but not send any.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Button("Set up account…") { model.isPresentingTzaSetup = true }
                    .buttonStyle(.borderedProminent)
            }
            Spacer(minLength: 0)
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.orange.opacity(0.1)))
    }
}

/// Sets up the selected tza account: every key of its keyring proves possession for the
/// address, then its `init_account` is estimated, approved, signed by its `default` key and sent
/// with exactly the approved limits (S14; `WalletViewModel.prepareInitTza` / `createTza`). One
/// password opens the account's keys, as Create account set it.
struct TzaSetupSheet: View {
    @Bindable var model: WalletViewModel
    @Environment(\.dismiss) private var dismiss
    @State private var prepared: WalletViewModel.TzaInitEstimate?
    @State private var lockedKeys: [Wallet] = []
    @State private var password = ""
    @State private var working = false
    @State private var errorMessage: String?
    @State private var result: (hash: String, level: Int)?

    private var account: Wallet? { model.selectedWallet }

    /// Whether the password must be typed: to open keys for their proofs, or to sign.
    private var needsPassword: Bool {
        if !lockedKeys.isEmpty { return true }
        guard let holder = prepared?.signer else { return false }
        return model.needsOwnPassphrase(for: holder)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Set up account").font(.title2.weight(.semibold))
            if let result {
                Label("Set up in block \(result.level.formatted()).", systemImage: "checkmark.seal.fill").foregroundStyle(.green)
                Text("Its keys sign for it from now on; Keys… shows and changes its keyring.").font(.callout).foregroundStyle(.secondary)
                if let url = model.network.explorerURL(operation: result.hash) { Link("View in explorer", destination: url) }
                HStack { Spacer(); Button("Done") { dismiss() }.keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent) }
            } else {
                Text("This sends the account's first operation: it creates the account on chain with its keyring, the ML-DSA-44 key “default” and the rescue key. It is paid from the account's own tez and signed by “default”.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if prepared != nil || !lockedKeys.isEmpty {
                    Form {
                        if let prepared {
                            LabeledContent("Fee", value: AssetBalance.format(prepared.estimate.fee, symbol: "tz"))
                            LabeledContent("Storage burn", value: AssetBalance.format(prepared.estimate.burn, symbol: "tz"))
                            LabeledContent("Total", value: AssetBalance.format(prepared.estimate.total, symbol: "tz"))
                        }
                        if needsPassword {
                            if let holder = prepared?.signer, lockedKeys.isEmpty {
                                PasswordField(model: model, wallet: holder, text: $password)
                            } else {
                                SecureField("Password of the account's keys", text: $password)
                            }
                        }
                    }
                    .formStyle(.grouped).scrollDisabled(true)
                } else if errorMessage == nil {
                    HStack { ProgressView().controlSize(.small); Text("Proving the keys and estimating…").font(.callout).foregroundStyle(.secondary) }
                }
                if let errorMessage { Text(errorMessage).font(.callout).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }
                HStack {
                    if working { ProgressView().controlSize(.small) }
                    Spacer()
                    Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                    if prepared == nil, !lockedKeys.isEmpty {
                        Button("Continue") { Task { await estimate() } }
                            .keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent)
                            .disabled(working || password.isEmpty)
                    } else {
                        Button("Set Up", action: send)
                            .keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent)
                            .disabled(prepared == nil || working || (needsPassword && password.isEmpty))
                    }
                }
            }
        }
        .padding(20)
        .frame(width: 480)
        .task { await estimate() }
        .onDisappear { password = "" }
    }

    private func estimate() async {
        guard let account else { return }
        errorMessage = nil
        working = true
        defer { working = false }
        let passwords = password.isEmpty ? [:] : Dictionary(uniqueKeysWithValues: lockedKeys.map { ($0.id, password) })
        do {
            prepared = try await model.prepareInitTza(account, passwords: passwords)
            lockedKeys = []
        } catch let WalletViewModel.KeyringAttemptError.passwordsNeeded(wallets) {
            if !lockedKeys.isEmpty { errorMessage = "That password did not open the account's keys." }
            lockedKeys = wallets
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func send() {
        guard let prepared else { return }
        errorMessage = nil
        working = true
        Task {
            defer { working = false }
            do { result = try await model.createTza(prepared, passphrase: password.isEmpty ? nil : password) } catch { errorMessage = error.localizedDescription }
        }
    }
}

#Preview {
    TzaSetupSheet(model: .preview())
}
