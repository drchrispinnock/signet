import SwiftUI

/// The keys of a stateful account's keyring (protocol Vienna), with adding a new key of a chosen
/// type, removing a key and making a key the `default` (keeping the old default under another name
/// or not). Every change is a call of the account to itself, signed by name by a
/// key of the keyring Signet holds, `default` first (`WalletViewModel+Keyring.swift`). Which key
/// signs the account's other operations is chosen in the header ("Signs with").
struct KeyringSheet: View {
    @Bindable var model: WalletViewModel
    @Environment(\.dismiss) private var dismiss

    enum Step: Equatable { case list, preparing, chooseDefault(String), replaceRescue, confirm, sending, done(hash: String, level: Int) }

    @State private var step: Step = .list
    @State private var loading = true
    @State private var scheme: AddressScheme = .tz5
    @State private var newName = Keyring.suggestedName(for: .tz5)
    @State private var protectKey: Bool
    @State private var keyPassword = ""
    @State private var keyConfirm = ""
    @State private var passphrase = ""
    @State private var prepared: WalletViewModel.NamedCallEstimate?
    @State private var errorMessage: String?
    /// Making a key the default: whether the old default stays, under which name, and the
    /// passwords of the keys that must prove possession again (by wallet id).
    @State private var keepOldDefault = true
    @State private var oldDefaultName = "previous"
    @State private var proofPasswords: [String: String] = [:]
    @State private var proofWallets: [Wallet] = []
    @State private var preparingDefault = false
    /// Replacing the rescue key: its password, and the rescue key to export.
    @State private var protectRescue = false
    @State private var rescuePassword = ""
    @State private var rescueConfirm = ""
    /// The key being exported (Export… on its row).
    @State private var exportingRescue: Wallet?

    init(model: WalletViewModel) {
        self.model = model
        _protectKey = State(initialValue: model.network.isMainnet)
    }

    private var wallet: Wallet? { model.selectedWallet }
    private var keyring: [KeyringKey]? { wallet.flatMap(model.knownKeyring(for:)) }
    private var needsPassphrase: Bool { model.needsOwnPassphrase(for: prepared?.signer) }

    private var keyPasswordProblem: String? {
        guard protectKey else { return nil }
        if keyPassword.count < WalletViewModel.minimumPassphraseLength { return "At least \(WalletViewModel.minimumPassphraseLength) characters." }
        if keyPassword != keyConfirm { return "The passwords do not match." }
        return nil
    }

    private var nameProblem: String? {
        if newName.isEmpty { return nil }
        if !Keyring.isValidName(newName) { return "1 to 31 letters, digits, “_” or “-”." }
        if keyring?.contains(where: { $0.name == newName }) == true { return "The keyring already has a key named “\(newName)”." }
        return nil
    }

    private var canAdd: Bool {
        guard let wallet, let keyring else { return false }
        return model.keyringChangeSigner(of: wallet) != nil && !newName.isEmpty && nameProblem == nil && keyPasswordProblem == nil
            && keyring.count < Keyring.maximumKeys
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                if let wallet { AccountAvatarView(address: wallet.address, size: 40) }
                VStack(alignment: .leading, spacing: 2) {
                    Text("Keys").font(.title2.weight(.semibold))
                    if let wallet { Text("\(wallet.alias)  \(wallet.address.shortened())").font(.callout).foregroundStyle(.secondary) }
                }
            }
            switch step {
            case .list, .preparing:
                keyList
                addSection
            case .chooseDefault(let name):
                chooseDefault(name)
            case .replaceRescue:
                replaceRescue
            case .confirm:
                if let prepared { confirm(prepared) }
            case .sending:
                HStack(spacing: 8) { ProgressView().controlSize(.small); Text("Changing the keys…").font(.callout).foregroundStyle(.secondary) }
            case .done(let hash, let level):
                done(hash: hash, level: level)
            }
            if let errorMessage { Text(errorMessage).font(.callout).foregroundStyle(.red).textSelection(.enabled).fixedSize(horizontal: false, vertical: true) }
            buttons
        }
        .padding(20)
        .frame(width: 600)
        .task { await reload() }
        .onDisappear { passphrase = ""; keyPassword = ""; keyConfirm = ""; proofPasswords = [:]; rescuePassword = ""; rescueConfirm = "" }
        .sheet(item: $exportingRescue) { held in ExportKeySheet(model: model, wallet: held) }
    }

    private var keyList: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("This account's keyring").font(.headline)
            if loading && keyring == nil {
                ProgressView().controlSize(.small)
            } else if let keyring, let wallet {
                let signer = model.operationSigningKey(of: wallet)
                ForEach(keyring) { key in
                    HStack(spacing: 10) {
                        Image(systemName: key.isRescueKey ? "lifepreserver" : key.isPostQuantum ? "lock.shield" : "key")
                            .foregroundStyle(key.isPostQuantum ? .green : .secondary).frame(width: 18)
                        VStack(alignment: .leading, spacing: 1) {
                            HStack(spacing: 6) {
                                Text(key.name).font(.body.weight(.medium))
                                if let former = model.formerKeyName(of: key, for: wallet) {
                                    Text("was “\(former)”").font(.caption).foregroundStyle(.secondary)
                                        .help("Signet remembers this key's earlier name; the chain keeps only the current one.")
                                }
                                Text(key.schemeName).font(.caption).foregroundStyle(.secondary)
                                Text(holderText(key, of: wallet)).font(.caption).foregroundStyle(holderColour(key, of: wallet))
                                if signer?.key == key, !key.isRescueKey {
                                    Text("signs").font(.caption2.weight(.semibold)).padding(.horizontal, 5).padding(.vertical, 1)
                                        .background(Capsule().fill(Color.accentColor.opacity(0.18)))
                                        .help("Signet signs this account's operations with this key (Signs with, in the header).")
                                }
                            }
                            Text(key.publicKey).font(.caption.monospaced()).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                        }
                        Spacer()
                        if !key.isDefault, !key.isRescueKey, model.keyringChangeSigner(of: wallet) != nil {
                            Button("Make Default…") {
                                errorMessage = nil; keepOldDefault = true; oldDefaultName = "previous"; proofWallets = []; proofPasswords = [:]
                                step = .chooseDefault(key.name)
                            }
                            .disabled(step != .list)
                            Button("Remove…") { Task { await prepareRemove(key.name) } }.disabled(step != .list)
                        }
                        if let held = model.softwareHolder(of: key, for: wallet) {
                            Button("Export…") { exportingRescue = held }
                                .help("Show the key “\(held.alias)” and print its recovery sheet")
                                .disabled(step != .list)
                        }
                        if key.isRescueKey {
                            if model.keyringChangeSigner(of: wallet) != nil {
                                Button("Replace…") {
                                    errorMessage = nil; protectRescue = model.network.isMainnet; rescuePassword = ""; rescueConfirm = ""
                                    proofWallets = []; proofPasswords = [:]
                                    step = .replaceRescue
                                }
                                .disabled(step != .list)
                            }
                        }
                    }
                    .padding(.vertical, 2)
                }
                Text("Every key but the rescue key can sign this account's operations and change its keys. The rescue key signs nothing: it is kept for a protocol amendment that would retire a broken signature scheme.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } else {
                Text("This account is not a stateful account.").font(.callout).foregroundStyle(.secondary)
            }
        }
    }

    private func holderText(_ key: KeyringKey, of account: Wallet) -> String {
        if key.isRescueKey {
            return model.wallets.first { $0.publicKey == key.publicKey }.map { "held as “\($0.alias)”" } ?? "not in this wallet"
        }
        guard let holder = model.walletHolding(key, of: account) else { return "not in this wallet" }
        return holder.id == account.id ? "this account's own key" : "held as “\(holder.alias)”"
    }

    private func holderColour(_ key: KeyringKey, of account: Wallet) -> Color {
        let held = key.isRescueKey ? model.wallets.contains { $0.publicKey == key.publicKey } : model.walletHolding(key, of: account) != nil
        return held ? .secondary : .orange
    }

    private var addSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Add a key").font(.headline)
            Text("Signet makes a new key of this type, stores it in the wallet directory as “\(Keyring.alias(for: wallet?.alias ?? "", keyName: newName))”, has it prove possession for this account and adds it to the keyring.\(scheme == .tz5 ? " An ML-DSA-44 key is post-quantum; Vienna takes it only inside a keyring." : "")\(scheme == .tz6 ? " An SLH-DSA key is post-quantum too, but its signature is 7,856 bytes: every operation it signs costs more, and signing takes a second or two." : "")")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Form {
                Picker("Key type", selection: $scheme) {
                    ForEach(Keyring.addableSchemes, id: \.self) { Text(Keyring.label(for: $0)).tag($0) }
                }
                .onChange(of: scheme) { old, new in
                    // The suggested name follows the type until the user types their own.
                    if newName == Keyring.suggestedName(for: old) || newName.isEmpty { newName = Keyring.suggestedName(for: new) }
                }
                TextField("Key name", text: $newName)
                if let nameProblem { Text(nameProblem).font(.callout).foregroundStyle(.orange) }
                Toggle("Protect the new key with a password", isOn: $protectKey)
                if protectKey {
                    SecureField("Key password", text: $keyPassword)
                    SecureField("Confirm password", text: $keyConfirm)
                    if !keyPassword.isEmpty, let problem = keyPasswordProblem { Text(problem).font(.callout).foregroundStyle(.orange) }
                }
                if let wallet, keyring != nil, model.keyringChangeSigner(of: wallet) == nil {
                    Text("Signet holds no key of this keyring it can sign a change with (a Ledger, AirGap or remote signer cannot sign by name yet).")
                        .font(.callout).foregroundStyle(.orange)
                }
            }
            .formStyle(.grouped)
            .scrollDisabled(true)
            .disabled(step == .preparing || keyring == nil)
            if step == .preparing {
                HStack(spacing: 8) { ProgressView().controlSize(.small); Text("Preparing…").font(.callout).foregroundStyle(.secondary) }
            }
        }
    }

    private func confirm(_ prepared: WalletViewModel.NamedCallEstimate) -> some View {
        Form {
            switch prepared.call {
            case .addKey(let name, let publicKey, _):
                LabeledContent("Add key", value: "\(name), \(Keyring.schemeName(ofPublicKey: publicKey))")
                Text("With its proof of possession for this account on \(model.network.name).").font(.callout).foregroundStyle(.secondary)
                LabeledContent("Stored as", value: prepared.keyAlias ?? "")
                Text(publicKey).font(.caption.monospaced()).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                if !prepared.madeKey { Text("The key an earlier attempt made for this name is used again.").font(.callout).foregroundStyle(.secondary) }
            case .setKeys(let keys):
                LabeledContent("New keyring", value: keys.map(\.name).joined(separator: ", "))
                ForEach(keys, id: \.name) { key in
                    LabeledContent(key.name, value: Keyring.schemeName(ofPublicKey: key.publicKey) + formerSuffix(key.publicKey))
                }
                if let alias = prepared.keyAlias {
                    LabeledContent("New rescue key", value: "stored as “\(alias)”")
                    if !prepared.madeKey { Text("The rescue key an earlier attempt made is used again.").font(.callout).foregroundStyle(.secondary) }
                }
                Text("The keyring is replaced as a whole, each key with its proof of possession. A key left out can no longer sign for this account.")
                    .font(.callout).foregroundStyle(.secondary)
            case .removeKey(let name):
                LabeledContent("Remove key", value: name)
                Text("Its secret stays in the wallet directory; it simply stops being able to sign for this account.").font(.callout).foregroundStyle(.secondary)
            case .transfer(let to, let mutez):
                LabeledContent("Send", value: "\(mutez) mutez to \(to.shortened())")
            }
            LabeledContent("Signed by", value: "the key “\(prepared.keyName)”" + (prepared.signer.id == prepared.context.wallet.id ? "" : ", held as “\(prepared.signer.alias)”"))
            LabeledContent("Fee", value: AssetBalance.format(prepared.estimate.fee, symbol: "tz"))
            if prepared.estimate.burn > 0 { LabeledContent("Storage", value: AssetBalance.format(prepared.estimate.burn, symbol: "tz")) }
            LabeledContent("Total", value: AssetBalance.format(prepared.estimate.fee + prepared.estimate.burn, symbol: "tz"))
            if prepared.signer.keyKind == .encrypted { PasswordField(model: model, wallet: prepared.signer, text: $passphrase) }
        }
        .formStyle(.grouped)
    }

    private func done(hash: String, level: Int) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("The keyring was changed", systemImage: "checkmark.seal.fill").foregroundStyle(.green)
            Text("Included in block \(level.formatted()).").font(.callout).foregroundStyle(.secondary)
            HStack(spacing: 8) {
                Text(hash).font(.callout.monospaced()).textSelection(.enabled).lineLimit(1).truncationMode(.middle)
                if let url = model.network.explorerURL(operation: hash) { Link("View in explorer", destination: url) }
            }
            keyList
        }
    }

    /// “, now “x”” style note for a key of the new keyring: the name it has in the keyring today.
    private func formerSuffix(_ publicKey: String) -> String {
        guard let current = keyring?.first(where: { $0.publicKey == publicKey }) else { return "" }
        return ", now “\(current.name)”"
    }

    private func chooseDefault(_ name: String) -> some View {
        let chosen = keyring?.first { $0.name == name }
        let old = keyring?.first(where: \.isDefault)
        let oldNameProblem: String? = !keepOldDefault ? nil
            : !Keyring.isValidName(oldDefaultName) || oldDefaultName == StatefulAccount.defaultKeyName || oldDefaultName == StatefulAccount.rescueKeyName
                ? "1 to 31 letters, digits, “_” or “-”, not “default” or “rescue_key”."
            : keyring?.contains(where: { $0.name == oldDefaultName && $0.name != name }) == true ? "The keyring already has a key named “\(oldDefaultName)”." : nil
        return VStack(alignment: .leading, spacing: 10) {
            Text("Make “\(name)” the default key").font(.headline)
            Text("The keyring is replaced as a whole: “\(name)” (\(chosen?.schemeName ?? "")) becomes “default” and the other keys stay as they are. From then on this account's operations on Tezos are signed by name, and a plain signature by the address's own key is no longer accepted: dApps and consensus key changes cannot be signed for it yet.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Form {
                Picker("The current default (\(old?.schemeName ?? ""))", selection: $keepOldDefault) {
                    Text("Keep it under another name").tag(true)
                    Text("Remove it").tag(false)
                }
                .pickerStyle(.radioGroup)
                if keepOldDefault {
                    TextField("Name for it", text: $oldDefaultName)
                    if let oldNameProblem { Text(oldNameProblem).font(.callout).foregroundStyle(.orange) }
                    if chosen?.isPostQuantum == true, old?.isPostQuantum == false {
                        Label("A key that is kept can still sign everything for this account. Keeping a classical key leaves the account as open to a quantum computer as before.", systemImage: "exclamationmark.triangle")
                            .font(.callout).foregroundStyle(.orange)
                    }
                } else if let wallet, old?.publicKey == wallet.publicKey {
                    Label("The address's own key will no longer sign for this account on Tezos. It still signs on \(Brand.l2), where the account is not stateful.", systemImage: "info.circle")
                        .font(.callout).foregroundStyle(.secondary)
                }
                if !proofWallets.isEmpty {
                    Text("Every key of the new keyring proves possession again. These keys need their passwords:").font(.callout).foregroundStyle(.secondary)
                    ForEach(proofWallets) { held in
                        SecureField("Password for “\(held.alias)”", text: Binding(get: { proofPasswords[held.id] ?? "" }, set: { proofPasswords[held.id] = $0 }))
                    }
                }
            }
            .formStyle(.grouped)
            .scrollDisabled(true)
            .disabled(preparingDefault)
            HStack {
                if preparingDefault {
                    ProgressView().controlSize(.small)
                    Text("Proving possession and estimating…").font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                Button("Back") { proofPasswords = [:]; proofWallets = []; errorMessage = nil; step = .list }
                Button("Continue…") { Task { await prepareSetDefault(name) } }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
                    .disabled(preparingDefault || oldNameProblem != nil || proofWallets.contains { (proofPasswords[$0.id] ?? "").isEmpty })
            }
        }
    }

    private var rescuePasswordProblem: String? {
        guard protectRescue else { return nil }
        if rescuePassword.count < WalletViewModel.minimumPassphraseLength { return "At least \(WalletViewModel.minimumPassphraseLength) characters." }
        if rescuePassword != rescueConfirm { return "The passwords do not match." }
        return nil
    }

    /// Replacing the rescue key: a new SLH-DSA key, stored first, then the keyring set again
    /// with it in place of the old one (every key proving possession).
    private var replaceRescue: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Replace the rescue key").font(.headline)
            Text("Signet makes a new SLH-DSA rescue key, keeps it in the wallet directory, then sets the keyring again with it in place of the current one. The other keys stay as they are. Print the new key's recovery sheet once it is sent (Export…).")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Form {
                Toggle("Protect the new rescue key with a password", isOn: $protectRescue)
                if protectRescue {
                    SecureField("Rescue key password", text: $rescuePassword)
                    SecureField("Confirm password", text: $rescueConfirm)
                    if !rescuePassword.isEmpty, let problem = rescuePasswordProblem { Text(problem).font(.callout).foregroundStyle(.orange) }
                }
                if !proofWallets.isEmpty {
                    Text("Every key of the new keyring proves possession again. These keys need their passwords:").font(.callout).foregroundStyle(.secondary)
                    ForEach(proofWallets) { held in
                        SecureField("Password for “\(held.alias)”", text: Binding(get: { proofPasswords[held.id] ?? "" }, set: { proofPasswords[held.id] = $0 }))
                    }
                }
            }
            .formStyle(.grouped)
            .scrollDisabled(true)
            .disabled(preparingDefault)
            HStack {
                if preparingDefault {
                    ProgressView().controlSize(.small)
                    Text("Making the key, proving possession and estimating…").font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                Button("Back") { proofPasswords = [:]; proofWallets = []; errorMessage = nil; step = .list }
                Button("Continue…") { Task { await prepareReplaceRescue() } }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
                    .disabled(preparingDefault || rescuePasswordProblem != nil || proofWallets.contains { (proofPasswords[$0.id] ?? "").isEmpty })
            }
        }
    }

    private func prepareReplaceRescue() async {
        errorMessage = nil
        preparingDefault = true
        defer { preparingDefault = false }
        do {
            prepared = try await model.prepareReplaceRescueKey(rescuePassword: protectRescue ? rescuePassword : nil, passwords: proofPasswords)
            proofPasswords = [:]
            step = .confirm
        } catch WalletViewModel.KeyringAttemptError.passwordsNeeded(let wallets) {
            proofWallets = wallets
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private var buttons: some View {
        HStack {
            Spacer()
            switch step {
            case .list, .preparing:
                Button("Close", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Add Key…") { Task { await prepareAdd() } }
                    .keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent).disabled(!canAdd || step == .preparing)
            case .confirm:
                Button("Back") { prepared = nil; passphrase = ""; step = .list }
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Confirm") { Task { await send() } }
                    .keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent)
                    .disabled(needsPassphrase && passphrase.isEmpty)
            case .chooseDefault, .replaceRescue:
                EmptyView()
            case .sending:
                Button("Close", role: .cancel) { dismiss() }.disabled(true)
            case .done:
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent)
            }
        }
    }

    private func reload() async {
        loading = true
        defer { loading = false }
        do { try await model.reloadSelectedKeyring() } catch { errorMessage = error.localizedDescription }
    }

    private func prepareAdd() async {
        errorMessage = nil
        step = .preparing
        do {
            prepared = try await model.prepareAddKey(name: newName, scheme: scheme, keyPassword: protectKey ? keyPassword : nil)
            step = .confirm
        } catch {
            errorMessage = error.localizedDescription
            step = .list
        }
    }

    private func prepareRemove(_ name: String) async {
        errorMessage = nil
        step = .preparing
        do {
            prepared = try await model.prepareRemoveKey(name: name)
            step = .confirm
        } catch {
            errorMessage = error.localizedDescription
            step = .list
        }
    }

    private func prepareSetDefault(_ name: String) async {
        errorMessage = nil
        preparingDefault = true
        defer { preparingDefault = false }
        do {
            prepared = try await model.prepareSetDefault(name: name, keepOldAs: keepOldDefault ? oldDefaultName : nil, passwords: proofPasswords)
            proofPasswords = [:]
            step = .confirm
        } catch WalletViewModel.KeyringAttemptError.passwordsNeeded(let wallets) {
            proofWallets = wallets
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func send() async {
        guard let prepared else { return }
        errorMessage = nil
        step = .sending
        do {
            let (hash, level) = try await model.performNamedCall(prepared, passphrase: needsPassphrase ? passphrase : nil)
            passphrase = ""
            step = .done(hash: hash, level: level)
        } catch {
            errorMessage = error.localizedDescription
            step = .confirm
        }
    }
}
