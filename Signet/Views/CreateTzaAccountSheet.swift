import AppKit
import SwiftUI

/// Creates a tza account (protocol Vienna; `TzaAccount`, `WalletViewModel+Tza.swift`): an account
/// that is a keyring from the start, with a `default` key (ML-DSA-44 unless another is chosen)
/// and an SLH-DSA rescue key, and no key of its own. Three steps, each confirmed: the keys,
/// address and record are made and kept before anything moves; one of the wallet's accounts
/// funds the address, since the account pays for its own creation; then every key proves
/// possession for the address and the account is created, signed by `default`. Opened on a
/// tza account whose creation was cut short, it picks up at funding.
struct CreateTzaAccountSheet: View {
    @Bindable var model: WalletViewModel
    @Environment(\.dismiss) private var dismiss

    enum Step: Equatable { case compose, making, fund, funding, prepare, confirm, sending, done(hash: String, level: Int) }

    @State private var step: Step
    @State private var account: Wallet?
    @State private var alias = ""
    @State private var scheme: AddressScheme = TzaAccount.defaultKeySchemes[0]
    @State private var protectKey: Bool
    @State private var keyPassword = ""
    @State private var keyConfirm = ""
    @State private var protectRescueKey: Bool
    @State private var rescuePassword = ""
    @State private var rescueConfirm = ""
    @State private var funderID: String?
    @State private var amount = "1"
    @State private var funderPassword = ""
    @State private var funding: WalletViewModel.BridgeEstimate?
    @State private var estimatingFunding = false
    @State private var proofWallets: [Wallet] = []
    @State private var proofPasswords: [String: String] = [:]
    @State private var prepared: WalletViewModel.TzaInitEstimate?
    @State private var signPassword = ""
    @State private var errorMessage: String?

    init(model: WalletViewModel) {
        self.model = model
        let resuming = model.isTzaPending(model.selectedWallet) ? model.selectedWallet : nil
        _account = State(initialValue: resuming)
        _step = State(initialValue: resuming == nil ? .compose : .fund)
        _protectKey = State(initialValue: model.network.isMainnet)
        _protectRescueKey = State(initialValue: model.network.isMainnet)
        _funderID = State(initialValue: model.tzaFunders.first(where: { $0.id == model.selectedWallet?.id })?.id ?? model.tzaFunders.first?.id)
    }

    private var funder: Wallet? { model.tzaFunders.first { $0.id == funderID } }
    private var amountValue: Decimal? { Decimal(string: amount.replacingOccurrences(of: ",", with: "."), locale: Locale(identifier: "en_US_POSIX")) }

    private func passwordProblem(_ on: Bool, _ password: String, _ confirm: String) -> String? {
        guard on else { return nil }
        if password.count < WalletViewModel.minimumPassphraseLength { return "At least \(WalletViewModel.minimumPassphraseLength) characters." }
        if password != confirm { return "The passwords do not match." }
        return nil
    }

    private var canMake: Bool {
        step == .compose && !alias.trimmingCharacters(in: .whitespaces).isEmpty
            && passwordProblem(protectKey, keyPassword, keyConfirm) == nil && passwordProblem(protectRescueKey, rescuePassword, rescueConfirm) == nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                if let account { AccountAvatarView(address: account.address, size: 40) }
                VStack(alignment: .leading, spacing: 2) {
                    Text("Create tza account").font(.title2.weight(.semibold))
                    if let account { Text("\(account.alias)  \(account.address.shortened())").font(.callout).foregroundStyle(.secondary) }
                }
            }
            switch step {
            case .compose, .making: compose
            case .fund, .funding: fund
            case .prepare:
                if proofWallets.isEmpty {
                    progress("Proving the keys and estimating the creation…")
                } else {
                    proofPasswordsForm
                }
            case .confirm: if let prepared { confirm(prepared) }
            case .sending: progress("Creating the account…")
            case .done(let hash, let level): done(hash: hash, level: level)
            }
            if let errorMessage { Text(errorMessage).font(.callout).foregroundStyle(.red).textSelection(.enabled) }
            buttons
        }
        .padding(20)
        .frame(width: 600)
        .onDisappear { keyPassword = ""; keyConfirm = ""; rescuePassword = ""; rescueConfirm = ""; funderPassword = ""; signPassword = ""; proofPasswords = [:] }
    }

    private func progress(_ text: String) -> some View {
        HStack(spacing: 8) { ProgressView().controlSize(.small); Text(text).font(.callout).foregroundStyle(.secondary) }
    }

    // MARK: Steps

    private var compose: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("A tza account is a keyring from the start: it has no key of its own, and the keys of its keyring sign for it by name. Its address is fixed by its first keys and a random salt, so it stays the same when keys are added, replaced or removed later.")
                .font(.callout).foregroundStyle(.secondary)
            Text("Signet makes its default key and an SLH-DSA rescue key, keeps both in the wallet directory, then asks you to fund the address from one of your accounts, since the account pays for its own creation. It exists only on \(model.network.name).")
                .font(.callout).foregroundStyle(.secondary)
            Form {
                TextField("Name", text: $alias)
                Picker("Default key", selection: $scheme) {
                    ForEach(TzaAccount.defaultKeySchemes, id: \.self) { Text(Keyring.label(for: $0)).tag($0) }
                }
                Toggle("Protect the default key with a password", isOn: $protectKey)
                if protectKey {
                    SecureField("Password", text: $keyPassword)
                    SecureField("Confirm password", text: $keyConfirm)
                    if !keyPassword.isEmpty, let problem = passwordProblem(protectKey, keyPassword, keyConfirm) { Text(problem).font(.callout).foregroundStyle(.orange) }
                }
                Toggle("Protect the rescue key with a password", isOn: $protectRescueKey)
                if protectRescueKey {
                    SecureField("Rescue key password", text: $rescuePassword)
                    SecureField("Confirm password", text: $rescueConfirm)
                    if !rescuePassword.isEmpty, let problem = passwordProblem(protectRescueKey, rescuePassword, rescueConfirm) { Text(problem).font(.callout).foregroundStyle(.orange) }
                }
                if !protectKey || !protectRescueKey {
                    Text("A key without a password is stored unprotected in the wallet directory and its backups.").font(.callout).foregroundStyle(.secondary)
                }
            }
            .formStyle(.grouped)
            .disabled(step == .making)
            if step == .making { progress("Making the keys…") }
        }
    }

    private var fund: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let account {
                LabeledContent("Address") {
                    HStack(spacing: 6) {
                        Text(account.address.value).font(.callout.monospaced()).textSelection(.enabled)
                        Button { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(account.address.value, forType: .string) } label: { Image(systemName: "doc.on.doc") }
                            .buttonStyle(.borderless).help("Copy the address")
                    }
                }
            }
            Text("The keys are in the wallet directory and the account is in your list. Send it tez to pay for its creation (about 0.4 tez for an ML-DSA key and the rescue key) and anything you want it to hold. If it holds tez already, go straight on.")
                .font(.callout).foregroundStyle(.secondary)
            Form {
                Picker("From", selection: $funderID) {
                    ForEach(model.tzaFunders) { Text($0.alias).tag(Optional($0.id)) }
                }
                TextField("Amount (tez)", text: $amount)
                if let funding {
                    LabeledContent("Fee", value: AssetBalance.format(funding.estimate.fee, symbol: "tz"))
                    if funding.estimate.burn > 0 { LabeledContent("Storage", value: AssetBalance.format(funding.estimate.burn, symbol: "tz")) }
                }
                if let funder, model.needsPassphrase(for: funder) {
                    PasswordField(model: model, wallet: model.walletThatSigns(funder), text: $funderPassword)
                }
            }
            .formStyle(.grouped)
            .disabled(step == .funding)
            .onChange(of: funderID) { funding = nil }
            .onChange(of: amount) { funding = nil }
            if step == .funding { progress("Sending the tez and waiting for the block…") }
            if estimatingFunding { progress("Estimating the fee…") }
        }
    }

    private var proofPasswordsForm: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Every key proves it may enter the account's keyring. Enter the passwords of these keys:").font(.callout).foregroundStyle(.secondary)
            Form {
                ForEach(proofWallets) { wallet in
                    SecureField("Password for “\(wallet.alias)”", text: Binding(get: { proofPasswords[wallet.id] ?? "" }, set: { proofPasswords[wallet.id] = $0 }))
                }
            }
            .formStyle(.grouped)
        }
    }

    private func confirm(_ prepared: WalletViewModel.TzaInitEstimate) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Form {
                ForEach(prepared.account.keys, id: \.publicKey) { key in
                    LabeledContent(key.name) {
                        Text(key.publicKey).font(.caption.monospaced()).lineLimit(1).truncationMode(.middle).frame(maxWidth: 300)
                            .textSelection(.enabled).help(key.publicKey)
                    }
                }
                LabeledContent("Fee", value: AssetBalance.format(prepared.estimate.fee, symbol: "tz"))
                LabeledContent("Storage", value: AssetBalance.format(prepared.estimate.burn, symbol: "tz"))
                LabeledContent("Total, paid by the account", value: AssetBalance.format(prepared.estimate.total, symbol: "tz"))
                if model.needsOwnPassphrase(for: prepared.signer), proofPasswords[prepared.signer.id]?.isEmpty ?? true {
                    PasswordField(model: model, wallet: prepared.signer, text: $signPassword)
                }
            }
            .formStyle(.grouped)
            Text("Signed by “\(prepared.signer.alias)”, the account's default key.").font(.callout).foregroundStyle(.secondary)
        }
    }

    private func done(hash: String, level: Int) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("The tza account exists", systemImage: "checkmark.seal.fill").foregroundStyle(.green)
            Text("Included in block \(level.formatted()). Its keys sign for it from now on; Keys… shows and changes its keyring.")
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
            case .compose, .making:
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Make Keys") { Task { await make() } }
                    .keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent).disabled(!canMake)
            case .fund, .funding:
                Button("Later", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("It Holds Tez Already") { Task { await prepare() } }.disabled(step == .funding)
                if funding == nil {
                    Button("Estimate") { Task { await estimateFunding() } }
                        .keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent)
                        .disabled(funder == nil || (amountValue ?? 0) <= 0 || estimatingFunding)
                } else {
                    Button("Send") { Task { await sendFunding() } }
                        .keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent)
                        .disabled(step == .funding || (funder.map { model.needsPassphrase(for: $0) } == true && funderPassword.isEmpty))
                }
            case .prepare:
                Button("Later", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                if !proofWallets.isEmpty {
                    Button("Continue") { Task { await prepare() } }
                        .keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent)
                        .disabled(proofWallets.contains { (proofPasswords[$0.id] ?? "").isEmpty })
                }
            case .confirm:
                Button("Later", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Create") { Task { await create() } }
                    .keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent)
                    .disabled(prepared.map { model.needsOwnPassphrase(for: $0.signer) && signingPassword($0).isEmpty } ?? true)
            case .sending:
                Button("Cancel", role: .cancel) { dismiss() }.disabled(true)
            case .done:
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent)
            }
        }
    }

    private func signingPassword(_ prepared: WalletViewModel.TzaInitEstimate) -> String {
        let given = proofPasswords[prepared.signer.id] ?? ""
        return given.isEmpty ? signPassword : given
    }

    // MARK: Actions

    private func make() async {
        errorMessage = nil
        step = .making
        do {
            let wallet = try await model.makeTzaAccount(alias: alias, defaultScheme: scheme,
                                                        passphrase: protectKey ? keyPassword : nil,
                                                        rescuePassphrase: protectRescueKey ? rescuePassword : nil)
            account = wallet
            // The passwords just typed open the keys for their proofs.
            if let record = model.tzaRecord(for: wallet) {
                for key in record.keys {
                    guard let holder = model.wallets.first(where: { $0.publicKey == key.publicKey }) else { continue }
                    let password = key.isDefault ? (protectKey ? keyPassword : "") : (protectRescueKey ? rescuePassword : "")
                    if !password.isEmpty { proofPasswords[holder.id] = password }
                }
            }
            step = .fund
        } catch {
            errorMessage = error.localizedDescription
            step = .compose
        }
    }

    private func estimateFunding() async {
        guard let account, let funder, let value = amountValue else { return }
        errorMessage = nil
        estimatingFunding = true
        defer { estimatingFunding = false }
        do {
            funding = try await model.estimateTzaFunding(account, from: funder, amount: value)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func sendFunding() async {
        guard let account, let funding else { return }
        errorMessage = nil
        step = .funding
        do {
            _ = try await model.fundTza(account, approved: funding, passphrase: funderPassword.isEmpty ? nil : funderPassword)
            funderPassword = ""
            await prepare()
        } catch {
            errorMessage = error.localizedDescription
            self.funding = nil
            step = .fund
        }
    }

    private func prepare() async {
        guard let account else { return }
        errorMessage = nil
        step = .prepare
        let typed = proofWallets.isEmpty
        proofWallets = []
        do {
            prepared = try await model.prepareInitTza(account, passwords: proofPasswords)
            step = .confirm
        } catch let WalletViewModel.KeyringAttemptError.passwordsNeeded(wallets) {
            proofWallets = wallets
            if !typed { errorMessage = "A password did not open its key." }
        } catch TzaError.notFunded {
            errorMessage = TzaError.notFunded.localizedDescription
            step = .fund
        } catch {
            errorMessage = error.localizedDescription
            step = .fund
        }
    }

    private func create() async {
        guard let prepared else { return }
        errorMessage = nil
        step = .sending
        do {
            let password = signingPassword(prepared)
            let (hash, level) = try await model.createTza(prepared, passphrase: password.isEmpty ? nil : password)
            step = .done(hash: hash, level: level)
        } catch {
            errorMessage = error.localizedDescription
            step = .confirm
        }
    }
}

#Preview {
    CreateTzaAccountSheet(model: .preview())
}
