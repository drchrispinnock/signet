import AppKit
import SwiftUI

/// Upgrades the selected tz1–tz4 account to a stateful account (protocol Vienna): a 0 tez call
/// to the upgrader with a new SLH-DSA rescue key, its proof of possession and the account's
/// signed acknowledgment (`WalletViewModel.prepareAccountUpgrade` / `upgradeAccount`). The
/// address, balance, delegate and key stay as they are, and the key still signs as before;
/// what changes is that the account has a keyring, which can later hold more keys.
struct UpgradeAccountSheet: View {
    @Bindable var model: WalletViewModel
    @Environment(\.dismiss) private var dismiss

    enum Step: Equatable { case compose, preparing, confirm, sending, done(hash: String, level: Int) }

    @State private var step: Step = .compose
    @State private var passphrase = ""
    @State private var protectRescueKey: Bool
    @State private var rescuePassword = ""
    @State private var rescueConfirm = ""
    @State private var prepared: WalletViewModel.AccountUpgradeEstimate?
    @State private var errorMessage: String?

    init(model: WalletViewModel) {
        self.model = model
        _protectRescueKey = State(initialValue: model.network.isMainnet)
    }

    private var wallet: Wallet? { prepared?.context.wallet ?? model.selectedWallet }
    private var needsPassphrase: Bool { model.needsOwnPassphrase(for: wallet) }
    private var signsOnLedger: Bool { wallet?.keyKind == .ledger }

    private var rescuePasswordProblem: String? {
        guard protectRescueKey else { return nil }
        if rescuePassword.count < WalletViewModel.minimumPassphraseLength { return "At least \(WalletViewModel.minimumPassphraseLength) characters." }
        if rescuePassword != rescueConfirm { return "The passwords do not match." }
        return nil
    }

    private var canContinue: Bool {
        step == .compose && model.canUpgrade(wallet) && rescuePasswordProblem == nil && !(needsPassphrase && passphrase.isEmpty)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                if let wallet { AccountAvatarView(address: wallet.address, size: 40) }
                VStack(alignment: .leading, spacing: 2) {
                    Text("Upgrade to stateful account").font(.title2.weight(.semibold))
                    if let wallet { Text("\(wallet.alias)  \(wallet.address.shortened())").font(.callout).foregroundStyle(.secondary) }
                }
            }
            switch step {
            case .compose, .preparing:
                compose
            case .confirm:
                if let prepared { confirm(prepared) }
            case .sending:
                HStack(spacing: 8) { ProgressView().controlSize(.small); Text("Upgrading the account…").font(.callout).foregroundStyle(.secondary) }
                if signsOnLedger { LedgerPromptLabel(text: "Confirm the call to the upgrader on your Ledger…") }
            case .done(let hash, let level):
                done(hash: hash, level: level)
            }
            if let errorMessage { Text(errorMessage).font(.callout).foregroundStyle(.red).textSelection(.enabled) }
            buttons
        }
        .padding(20)
        .frame(width: 580)
        .onDisappear { passphrase = ""; rescuePassword = ""; rescueConfirm = "" }
    }

    private var compose: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("A stateful account keeps its address, balance, delegate and key, and its key still signs for it as before. What it gains is a keyring, which can later hold more keys, post-quantum ones included, without changing the address.")
                .font(.callout).foregroundStyle(.secondary)
            Text("The upgrade gives it a rescue key, a post-quantum SLH-DSA key kept in the wallet directory beside your keys. A rescue key cannot recover a lost key: it is there so that, if the network ever retires a signature scheme found to be insecure, you can still recover the account's funds. Keep it, and its backups, as safe as the account's key. The upgrade cannot be undone.")
                .font(.callout).foregroundStyle(.secondary)
            Form {
                Toggle("Protect the rescue key with a password", isOn: $protectRescueKey)
                if protectRescueKey {
                    SecureField("Rescue key password", text: $rescuePassword)
                    SecureField("Confirm password", text: $rescueConfirm)
                    if !rescuePassword.isEmpty, let problem = rescuePasswordProblem { Text(problem).font(.callout).foregroundStyle(.orange) }
                } else {
                    Text("The rescue key will be stored unprotected in the wallet directory and its backups.").font(.callout).foregroundStyle(.secondary)
                }
                if let wallet, wallet.keyKind == .encrypted { PasswordField(model: model, wallet: wallet, text: $passphrase) }
            }
            .formStyle(.grouped)
            .scrollDisabled(true)
            .disabled(step == .preparing)
            if step == .preparing {
                HStack(spacing: 8) { ProgressView().controlSize(.small); Text("Making the rescue key and signing the upgrade…").font(.callout).foregroundStyle(.secondary) }
                if signsOnLedger { LedgerPromptLabel(text: "Sign the acknowledgment of the upgrade on your Ledger…") }
            }
        }
    }

    private func confirm(_ prepared: WalletViewModel.AccountUpgradeEstimate) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Form {
                LabeledContent("Rescue key") {
                    VStack(alignment: .trailing, spacing: 2) {
                        Text(prepared.rescueKey.alias)
                        Text(prepared.upgrade.rescuePublicKey).font(.caption.monospaced()).lineLimit(1).truncationMode(.middle).frame(maxWidth: 280)
                            .textSelection(.enabled).help(prepared.upgrade.rescuePublicKey)
                    }
                }
                if !prepared.madeRescueKey {
                    Text("The rescue key an earlier attempt made for this account is used again.").font(.callout).foregroundStyle(.secondary)
                }
                LabeledContent("Fee", value: AssetBalance.format(prepared.estimate.fee, symbol: "tz"))
                if prepared.estimate.burn > 0 { LabeledContent("Storage", value: AssetBalance.format(prepared.estimate.burn, symbol: "tz")) }
                LabeledContent("Total", value: AssetBalance.format(prepared.estimate.fee + prepared.estimate.burn, symbol: "tz"))
                VStack(alignment: .leading, spacing: 4) {
                    Text("The account signed this statement").font(.callout)
                    Text(prepared.upgrade.statement).font(.caption.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
                }
            }
            .formStyle(.grouped)
            if let wallet, wallet.keyKind == .encrypted, needsPassphrase {
                Text("The account's password is asked again to sign the operation.").font(.callout).foregroundStyle(.secondary)
            }
        }
    }

    private func done(hash: String, level: Int) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("The account is now a stateful account", systemImage: "checkmark.seal.fill").foregroundStyle(.green)
            Text("Included in block \(level.formatted()). Its rescue key is “\(prepared?.rescueKey.alias ?? "")” in the wallet directory; keep the directory's backups safe.")
                .font(.callout).foregroundStyle(.secondary)
            HStack(spacing: 8) {
                Text(hash).font(.callout.monospaced()).textSelection(.enabled).lineLimit(1).truncationMode(.middle)
                if let url = model.network.explorerURL(operation: hash) { Link("View in explorer", destination: url) }
            }
        }
    }

    private var buttons: some View {
        HStack {
            Spacer()
            switch step {
            case .compose, .preparing:
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Continue") { Task { await prepare() } }
                    .keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent).disabled(!canContinue)
            case .confirm:
                Button("Back") { prepared = nil; step = .compose }
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Upgrade") { Task { await send() } }
                    .keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent)
                    .disabled(needsPassphrase && passphrase.isEmpty)
            case .sending:
                Button("Cancel", role: .cancel) { dismiss() }.disabled(true)
            case .done:
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent)
            }
        }
    }

    private func prepare() async {
        errorMessage = nil
        step = .preparing
        do {
            prepared = try await model.prepareAccountUpgrade(rescuePassword: protectRescueKey ? rescuePassword : nil, passphrase: needsPassphrase ? passphrase : nil)
            step = .confirm
        } catch {
            errorMessage = error.localizedDescription
            step = .compose
        }
    }

    private func send() async {
        guard let prepared else { return }
        errorMessage = nil
        step = .sending
        do {
            let (hash, level) = try await model.upgradeAccount(prepared, passphrase: needsPassphrase ? passphrase : nil)
            step = .done(hash: hash, level: level)
        } catch {
            errorMessage = error.localizedDescription
            step = .confirm
        }
    }
}

#Preview {
    UpgradeAccountSheet(model: .preview())
}
