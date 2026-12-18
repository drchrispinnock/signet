import SwiftUI

/// Left side of the header: alias (a dropdown that switches wallets), shortened address with a
/// copy button, then any Tezos Domains names.
struct WalletIdentityView: View {
    @Bindable var model: WalletViewModel
    let wallet: Wallet
    @State private var copied = false
    @State private var copiedEVM = false
    @AppStorage(ShowEVMAddress.key) private var showsEVMAddress = false

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            AccountAvatarView(address: wallet.address, network: model.network, size: 48)
            identity
        }
    }

    private var identity: some View {
        VStack(alignment: .leading, spacing: 4) {
            walletPicker
            // The tags sit on the address line, not beside the alias: a long alias left them no
            // room and they wrapped into a column. (Not in the menu's label either: AppKit draws
            // that label and drops backgrounds and overlays.)
            HStack(spacing: 6) {
                // Never wrap: in a narrow window the column shrank and the address broke
                // across two lines with a hyphen.
                Text(wallet.address.shortened())
                    .font(.body.monospaced())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .fixedSize()
                    .help(wallet.address.value)
                Button(action: copyAddress) {
                    Image(systemName: copied ? "checkmark" : "doc.on.doc")
                }
                .buttonStyle(.borderless)
                .help("Copy address")
                .accessibilityLabel("Copy address")
                Group {
                    if wallet.address.isContract { contractTag } else if wallet.keyKind == .none { watchOnlyTag }
                    if wallet.keyKind == .ledger { ledgerTag }
                    if wallet.keyKind == .airgap { airGapTag }
                    if wallet.keyKind == .remote { remoteTag }
                    if wallet.isSessionOnly { sessionTag }
                    if model.isRescueKey(wallet) { rescueKeyTag }
                    if model.selectedAccountIsStateful { statefulTag }
                    if model.isTzaPending(wallet) { tzaPendingTag }
                    if let held = model.keyringAccount(holding: wallet) { keyringKeyTag(held) }
                }
                .fixedSize()
                .padding(.leading, 2)
            }
            signsWithLine
            if showsEVMAddress, let evm = model.linkedEVMAddress.flatMap({ try? EVMAddress($0) }) {
                evmLine(evm)
            }
            ForEach(model.domains, id: \.self) { domain in
                Text(domain)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(domain)
            }
        }
    }

    /// The alias doubles as the wallet switcher.
    private var walletPicker: some View {
        Menu {
            let keyHolders = model.keyringKeyHolders
            let mine = model.wallets.filter { $0.keyKind != .none && !$0.isSLHDSAKey && !keyHolders.contains($0.id) }
            let keyringKeys = model.wallets.filter { keyHolders.contains($0.id) }
            let rescueKeys = model.wallets.filter { $0.keyKind != .none && $0.isSLHDSAKey && !keyHolders.contains($0.id) }
            let book = model.wallets.filter { $0.keyKind == .none && !$0.address.isContract }
            let contracts = model.wallets.filter { $0.address.isContract }
            if !mine.isEmpty {
                Section("My accounts") { ForEach(mine) { pickerItem($0) } }
            }
            if !book.isEmpty {
                Section("Address book") { ForEach(book) { pickerItem($0) } }
            }
            if !contracts.isEmpty {
                Section("Contracts") { ForEach(contracts) { pickerItem($0) } }
            }
            if !keyringKeys.isEmpty {
                Section("Keyring keys") { ForEach(keyringKeys) { pickerItem($0) } }
            }
            if !rescueKeys.isEmpty {
                Section("Rescue keys") { ForEach(rescueKeys) { pickerItem($0) } }
            }
        } label: {
            HStack(spacing: 6) {
                Text(wallet.alias)
                    .font(.title2.weight(.semibold))
                Image(systemName: "chevron.down")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Switch account")
        .accessibilityLabel("Account \(wallet.alias). Switch account")
    }

    private var contractTag: some View {
        Label("Contract", systemImage: "doc.text")
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Capsule().fill(.quaternary))
            .foregroundStyle(.secondary)
    }

    /// A tza account Signet made whose creation is not on chain yet: opens the sheet to finish it.
    private var tzaPendingTag: some View {
        Button { model.isPresentingCreateTza = true } label: {
            Label("Not created yet", systemImage: "hourglass")
                .font(.caption2.weight(.semibold))
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(Capsule().fill(Color.orange.opacity(0.2)))
                .foregroundStyle(.orange)
        }
        .buttonStyle(.plain)
        .help("This tza account's keys and address are in the wallet, but the account has not been created on the chain yet. Click to finish creating it.")
    }

    private var statefulTag: some View {
        Label("Stateful", systemImage: "key.2.on.ring")
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Capsule().fill(.quaternary))
            .foregroundStyle(.secondary)
            .help(model.selectedRescueKey.map { "A stateful account: its keyring holds its key and the rescue key “\($0.alias)”." }
                  ?? "A stateful account: its keyring holds its key and a rescue key, which is not in this wallet directory.")
    }

    /// "Signs with" under the address of a stateful account with more than one key Signet can
    /// sign with: which key of its keyring signs its layer 1 operations, and a menu to change it.
    @ViewBuilder private var signsWithLine: some View {
        let options = model.signingKeyOptions(for: wallet)
        if model.selectedAccountIsStateful, options.count > 1, let current = model.operationSigningKey(of: wallet) {
            Menu {
                ForEach(options, id: \.key) { option in
                    Button {
                        model.chooseSigningKey(option.key, for: wallet)
                    } label: {
                        if option.key == current.key {
                            Label(signingLabel(option.key, held: option.wallet), systemImage: "checkmark")
                        } else {
                            Text(signingLabel(option.key, held: option.wallet))
                        }
                    }
                }
                Divider()
                Button("Keys…") { model.isPresentingKeyring = true }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "signature").foregroundStyle(.secondary)
                    Text("Signs with “\(current.key.name)”").foregroundStyle(.secondary)
                    Text(current.key.schemeName).foregroundStyle(.tertiary)
                    Image(systemName: "chevron.down").font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
                }
                .font(.callout)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("The key of this account's keyring that signs its operations on Tezos. Another key signs by name; Etherlink is always signed by the account's own key.")
        }
    }

    private func signingLabel(_ key: KeyringKey, held: Wallet) -> String {
        "\(key.name) · \(key.schemeName)" + (held.id == wallet.id ? "" : " · “\(held.alias)”")
    }

    private func keyringKeyTag(_ held: (account: Wallet, key: KeyringKey)) -> some View {
        Label("Keyring key", systemImage: "key.horizontal")
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Capsule().fill(.quaternary))
            .foregroundStyle(.secondary)
            .help("The key “\(held.key.name)” of \(held.account.alias)'s keyring. It signs for that account; its own address is a separate one.")
    }

    private var rescueKeyTag: some View {
        Label("Rescue key", systemImage: "lifepreserver")
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Capsule().fill(.quaternary))
            .foregroundStyle(.secondary)
            .help("A post-quantum SLH-DSA key, the rescue key of a stateful account. Its own tz6 address holds no tez; keep the key and its backups safe.")
    }

    private var watchOnlyTag: some View {
        Label("Watch only", systemImage: "eye")
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Capsule().fill(.quaternary))
            .foregroundStyle(.secondary)
            .help("Signet has no key for this address; you can watch it and send to it.")
    }

    /// Orange, unlike the other tags: this key is lost at quit unless Remember key is used.
    private var sessionTag: some View {
        Label("Session only", systemImage: "clock.badge.exclamationmark")
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Capsule().fill(.orange.opacity(0.2)))
            .overlay(Capsule().strokeBorder(.orange.opacity(0.5), lineWidth: 1))
            .foregroundStyle(.orange)
            .help("A paper key held in memory only. It is not in the wallet directory or any backup and is forgotten when Signet quits. Use Remember key… in the menu to keep it.")
    }

    private var ledgerTag: some View {
        Label("Ledger", systemImage: "lock.rectangle.stack")
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Capsule().fill(.quaternary))
            .foregroundStyle(.secondary)
            .help("This key lives on a Ledger\(wallet.ledgerKey.map { " (\($0.fullPath))" } ?? ""). Operations are approved on the device.")
    }

    private var remoteTag: some View {
        Label("Remote signer", systemImage: "server.rack")
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Capsule().fill(.quaternary))
            .foregroundStyle(.secondary)
            .help("This key is held by a remote signer\(wallet.remoteSigner.map { " at \($0.endpoint)" } ?? ""). Signet sends it what is to be signed and checks every signature against the account's key.")
    }

    private var airGapTag: some View {
        Label("AirGap", systemImage: "iphone")
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Capsule().fill(.quaternary))
            .foregroundStyle(.secondary)
            .help("This key lives in AirGap Vault on a phone. Signet holds only the address and public key.")
    }

    private func pickerItem(_ candidate: Wallet) -> some View {
        Button {
            model.select(candidate)
        } label: {
            if candidate.id == wallet.id {
                Label(walletTitle(candidate), systemImage: "checkmark")
            } else {
                Text(walletTitle(candidate))
            }
        }
    }

    /// The account's EVM address (experimental "Show EVM address"), only once it is linked,
    /// shortened and set like the Tezos address.
    private func evmLine(_ evm: EVMAddress) -> some View {
        HStack(spacing: 6) {
            // Cut and set exactly like the Tezos address above it.
            Text("\(evm.checksummed.prefix(11))...\(evm.checksummed.suffix(8))")
                .font(.body.monospaced())
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .fixedSize()
                .help("\(evm.checksummed), this account on \(Brand.l2)'s EVM side")
            Button {
                let pasteboard = NSPasteboard.general
                pasteboard.clearContents()
                pasteboard.setString(evm.checksummed, forType: .string)
                copiedEVM = true
                Task {
                    try? await Task.sleep(for: .seconds(1.5))
                    copiedEVM = false
                }
            } label: {
                Image(systemName: copiedEVM ? "checkmark" : "doc.on.doc")
            }
            .buttonStyle(.borderless)
            .help("Copy EVM address")
            .accessibilityLabel("Copy EVM address")
        }
    }

    private func walletTitle(_ wallet: Wallet) -> String {
        "\(wallet.alias)  \(wallet.address.shortened())"
    }

    private func copyAddress() {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(wallet.address.value, forType: .string)
        copied = true
        Task {
            try? await Task.sleep(for: .seconds(1.5))
            copied = false
        }
    }
}

/// The hamburger menu in the top-right corner: app-level actions, not wallet switching.
struct AppMenuButton: View {
    @Bindable var model: WalletViewModel

    var body: some View {
        Menu {
            OperationsMenuItems(model: model, settingsShortcut: true)
        } label: {
            Image(systemName: "line.3.horizontal")
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .accessibilityLabel("Menu")
    }
}

/// The one list of account actions, shared by the burger menu and the menu bar's Operations
/// menu so the two can never drift: order, dividers, visibility, enabling and shortcuts.
/// Only the Settings item differs: the burger menu carries Cmd-comma, the menu bar leaves it
/// to the app menu's own Settings item.
struct OperationsMenuItems: View {
    @Bindable var model: WalletViewModel
    var settingsShortcut = false

    var body: some View {
        Group {
            Button("Create account…") { model.isPresentingCreateWallet = true }
                .keyboardShortcut("n", modifiers: .command)
            Button("Import account…") { model.isPresentingImportAccount = true }
                .keyboardShortcut("i", modifiers: [.command, .shift])
            Button("Connect Ledger…") { model.isPresentingConnectLedger = true }
                .keyboardShortcut("l", modifiers: [.command, .shift])
            Button("Connect Remote Signer…") { model.isPresentingConnectRemoteSigner = true }
            if model.hasCamera {
                Button("Scan QR code…") { model.isPresentingScanQR = true }
            }
            Button("Rename account…") { model.isPresentingRenameWallet = true }
                .disabled(model.selectedWallet == nil)
            Button("Export secret key…") { model.isPresentingExportKey = true }
                .disabled(!model.canExportSelectedKey)
            if model.canProveSelectedKey {
                Button("Create proof of possession…") { model.isPresentingProofOfPossession = true }
            }
            if model.canUpgradeSelectedAccount {
                Button("Upgrade to stateful account…") { model.isPresentingUpgrade = true }
            }
            if model.canManageSelectedKeyring {
                Button("Keys…") { model.isPresentingKeyring = true }
            }
            if model.isTzaPending(model.selectedWallet) {
                Button("Finish creating tza account…") { model.isPresentingCreateTza = true }
            } else if model.canCreateTzaAccount {
                Button("Create tza account…") { model.isPresentingCreateTza = true }
            }
            Divider()
            Button("Add address…") { model.isPresentingAddAddress = true }
                .keyboardShortcut("n", modifiers: [.command, .shift])
            if model.canRememberSelectedKey {
                Button("Remember key…") { model.isPresentingRememberKey = true }
            }
            Button("Forget account…") { model.isPresentingForget = true }
                .disabled(model.selectedWallet == nil)
            Divider()
            Button("dApps…") { model.isPresentingConnectDApp = true }
                .keyboardShortcut("d", modifiers: [.command, .shift])
            if model.canBridge {
                Button("Bridge…") { model.isPresentingBridge = true }
            }
            Button("Move assets…") { model.isPresentingMoveAssets = true }
                .disabled(!model.canMoveAssets)
            if model.canShield {
                Divider()
                Button("Shield tez…") { model.isPresentingShield = true }
                Button("Unshield tez…") { model.isPresentingUnshield = true }
                Button("Send shielded…") { model.isPresentingSendShielded = true }
                Button("Shielded address…") { model.isPresentingShieldedAddress = true }
            }
            Divider()
            Button("Create multisig…") { model.isPresentingCreateMultisig = true }
            Button("Add multisig…") { model.isPresentingAddMultisig = true }
            Button("Sign multisig transaction…") { model.isPresentingSignMultisig = true }
            Button("Submit multisig transaction…") { model.isPresentingSubmitMultisig = true }
            Divider()
            Button("Baking…") { model.isPresentingBaking = true }
                .disabled(model.selectedWallet == nil)
            if model.canGovern {
                Button("Governance…") { model.isPresentingGovernance = true }
            }
            Divider()
            Button("Networks…") { model.isPresentingNetworks = true }
            Button("Shielded settings…") { model.isPresentingShieldSettings = true }
            if settingsShortcut {
                SettingsLink { Text("Settings…") }
                    .keyboardShortcut(",", modifiers: .command)
            } else {
                SettingsLink { Text("Settings…") }
            }
            Button("Refresh") { Task { await model.refresh() } }
                .keyboardShortcut("r", modifiers: .command)
                .disabled(model.selectedWallet == nil)
        }
    }
}
