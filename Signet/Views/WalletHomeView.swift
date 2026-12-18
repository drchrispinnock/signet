import SwiftUI

/// The default screen from spec/EXAMPLE.png: header, action row, asset list, NFT grid.
/// With no wallets yet it shows a prompt to create the first address instead.
struct WalletHomeView: View {
    @Bindable var model: WalletViewModel
    /// Experimental Layer 2 branding: a change redraws the dashboard and reloads its rows' names.
    @AppStorage(Layer2Branding.key) private var branding: Layer2Branding = .etherlink

    var body: some View {
        VStack(spacing: 0) {
            content
                .padding(24)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            Divider()
            NodeStatusBar(monitor: model.nodeMonitor, layer2: model.l2Monitor)
        }
        .id(branding)
        .onChange(of: branding) { Task { await model.refresh() } }
        .frame(minWidth: 480, minHeight: 720)
        .appliesStoredAppearance()
        .showsLaunchDisclaimer()
        .task {
            model.nodeMonitor.start()
            model.l2Monitor.start()
            await model.refresh()
        }
        .sheet(isPresented: $model.isPresentingCreateWallet) {
            CreateWalletSheet(model: model)
        }
        .sheet(isPresented: $model.isPresentingRenameWallet) {
            RenameWalletSheet(model: model)
        }
        .sheet(isPresented: $model.isPresentingAddAddress) {
            AddAddressSheet(model: model)
        }
        .sheet(isPresented: $model.isPresentingConnectLedger) {
            ConnectLedgerSheet(model: model)
        }
        .sheet(isPresented: $model.isPresentingConnectRemoteSigner) {
            ConnectRemoteSignerSheet(model: model)
        }
        .sheet(isPresented: $model.isPresentingImportAccount) {
            ImportAccountSheet(model: model)
        }
        .sheet(isPresented: $model.isPresentingExportKey) {
            ExportKeySheet(model: model)
        }
        .sheet(isPresented: $model.isPresentingConsensusKeyProof) {
            ConsensusKeyProofSheet(model: model)
        }
        .sheet(isPresented: $model.isPresentingProofOfPossession) {
            ProofOfPossessionSheet(model: model)
        }
        .sheet(isPresented: $model.isPresentingForget) {
            ForgetAccountSheet(model: model)
        }
        .sheet(isPresented: $model.isPresentingRememberKey) {
            RememberKeySheet(model: model)
        }
        .sheet(isPresented: $model.isPresentingStaking) {
            StakingSheet(model: model)
        }
        .sheet(isPresented: $model.isPresentingBaking) {
            BakingSheet(model: model)
        }
        .sheet(isPresented: $model.isPresentingGovernance) {
            GovernanceSheet(model: model)
        }
        .sheet(isPresented: $model.isPresentingBuy) {
            BuySheet(model: model)
        }
        .sheet(isPresented: $model.isPresentingFaucet) {
            FaucetSheet(model: model)
        }
        .sheet(isPresented: $model.isPresentingConnectDApp) {
            DAppsSheet(model: model)
        }
        .sheet(isPresented: Binding(get: { model.airGapImport != nil }, set: { if !$0 { model.airGapImport = nil } })) {
            if let accounts = model.airGapImport { AddAirGapAccountSheet(model: model, accounts: accounts) }
        }
        .sheet(isPresented: $model.isPresentingScanQR, onDismiss: { model.routePendingScan() }) {
            ScanQRSheet(model: model)
        }
        .sheet(isPresented: $model.isPresentingBridge) { BridgeSheet(model: model) }
        .sheet(isPresented: $model.isPresentingMoveAssets) { MoveAssetsSheet(model: model) }
        .sheet(item: $model.nftOperation) { operation in TransferNFTSheet(model: model, operation: operation) }
        .sheet(item: $model.tokenOperation) { token in TransferTokenSheet(model: model, token: token) }
        .sheet(item: $model.domainOperation) { domain in TransferDomainSheet(model: model, domain: domain) }
        .sheet(item: $model.nftDownload) { download in DownloadNFTsSheet(downloader: model.nftDownloader, download: download) }
        .sheet(isPresented: $model.isPresentingShield) { ShieldSheet(model: model) }
        .sheet(isPresented: $model.isPresentingUnshield) { UnshieldSheet(model: model) }
        .sheet(isPresented: $model.isPresentingSendShielded) { SendShieldedSheet(model: model) }
        .sheet(isPresented: $model.isPresentingShieldedAddress) { ShieldedAddressSheet(model: model) }
        .sheet(isPresented: $model.isPresentingNetworks) { NetworksSheet(model: model) }
        .sheet(isPresented: $model.isPresentingShieldSettings) { ShieldSettingsSheet(model: model) }
        .sheet(isPresented: $model.isPresentingUpgrade) { UpgradeAccountSheet(model: model) }
        .sheet(isPresented: $model.isPresentingKeyring) { KeyringSheet(model: model) }
        .sheet(isPresented: $model.isPresentingTzaSetup) { TzaSetupSheet(model: model) }
        .sheet(isPresented: $model.isPresentingCreateMultisig) { CreateMultisigSheet(model: model) }
        .sheet(isPresented: $model.isPresentingAddMultisig) { AddMultisigSheet(model: model) }
        .sheet(isPresented: $model.isPresentingSignMultisig, onDismiss: { model.signMultisigPreset = nil }) { SignMultisigSheet(model: model) }
        .sheet(isPresented: $model.isPresentingSubmitMultisig) { SubmitMultisigSheet(model: model) }
        .sheet(item: Binding(get: { model.walletConnect.current }, set: { _ in })) { item in
            Group {
                switch item {
                case .proposal(let proposal): WalletConnectProposalSheet(model: model, proposal: proposal)
                case .request(let request): WalletConnectRequestSheet(model: model, request: request)
                }
            }
            .interactiveDismissDisabled()
        }
        .sheet(item: Binding(get: { model.dapps.current }, set: { _ in })) { request in
            DAppRequestSheet(model: model, request: request)
                .interactiveDismissDisabled()
        }
        .sheet(isPresented: $model.isPresentingSend, onDismiss: { model.sendPrefill = nil }) {
            if let wallet = model.selectedWallet {
                SendSheet(model: model, sender: wallet)
            }
        }
        .sheet(isPresented: $model.isPresentingReceive) {
            if let wallet = model.selectedWallet {
                ReceiveSheet(wallet: wallet, domains: model.domains, showsEtherlink: EtherlinkAlias.isOffered && model.network.hasL2 && wallet.address.isUsableOnEtherlink, model: model)
            }
        }
        .overlay(alignment: .bottom) {
            if let message = model.errorMessage {
                Text(message)
                    .font(.callout)
                    .foregroundStyle(.red)
                    .padding(8)
                    .padding(.bottom, 28)
            }
        }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 24) {
            if let wallet = model.selectedWallet {
                HStack(alignment: .top) {
                    WalletIdentityView(model: model, wallet: wallet)
                        .layoutPriority(1)
                    Spacer()
                    NetworkBadgeMenu(model: model)
                    AppMenuButton(model: model)
                }
                if let connecting = model.dappConnecting {
                    DAppConnectingNotice(model: model, connecting: connecting)
                }
                if !model.expiringDomains.isEmpty, !model.expiringDomainsDismissed {
                    ExpiringDomainsNotice(model: model)
                }
                if model.selectedTzaNeedsSetup { TzaSetupNotice(model: model) }
                ActionButtonsView(model: model)
                if model.accountNotOnChain {
                    AccountNotOnChainView(model: model, wallet: wallet)
                } else {
                    AssetListView(assets: model.assets)
                    DelegateRowView(model: model)
                }
                Divider()
                ActivityTabsView(model: model)
            } else {
                NoWalletsView(model: model)
            }
        }
    }
}

/// The user's Tezos Domains names that expire within two months, on the dashboard, soonest
/// first, each with a Renew link to Tezos Domains; dismissable for the session.
struct ExpiringDomainsNotice: View {
    @Bindable var model: WalletViewModel

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "calendar.badge.exclamationmark").foregroundStyle(.orange).font(.title3)
            VStack(alignment: .leading, spacing: 4) {
                ForEach(model.expiringDomains.prefix(3)) { name in
                    HStack(spacing: 6) {
                        Text("\(name.name) expires \(DomainReminders.phrase(until: name.expires, now: Date()))").font(.callout.weight(.medium))
                        Text("· \(name.owner)").font(.callout).foregroundStyle(.secondary)
                        if let url = URL(string: "https://app.tezos.domains/domain/\(name.name)") { Link("Renew", destination: url).font(.callout) }
                    }
                }
                if model.expiringDomains.count > 3 {
                    Text("and \(model.expiringDomains.count - 3) more").font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer()
            Button { model.expiringDomainsDismissed = true } label: { Image(systemName: "xmark") }
                .buttonStyle(.borderless).help("Hide until Signet starts again")
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.orange.opacity(0.1)))
    }
}

/// A dApp being connected from a browser link, a scan or the dApps sheet: the wait for its first
/// request, or why it did not come. Its request's own sheet replaces it.
struct DAppConnectingNotice: View {
    @Bindable var model: WalletViewModel
    let connecting: DAppConnecting

    var body: some View {
        HStack(spacing: 10) {
            switch connecting.phase {
            case .waiting: ProgressView().controlSize(.small)
            case .failed: Image(systemName: "exclamationmark.triangle").foregroundStyle(.orange)
            }
            Text(connecting.text).font(.callout)
            Spacer()
            Button { model.dappConnecting = nil } label: { Image(systemName: "xmark") }
                .buttonStyle(.borderless).help("Hide")
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 8).fill(failed ? Color.orange.opacity(0.1) : Color.accentColor.opacity(0.08)))
    }

    private var failed: Bool { if case .failed = connecting.phase { true } else { false } }
}

/// Shown when there is nothing to display yet.
struct NoWalletsView: View {
    @Bindable var model: WalletViewModel
    @State private var importError: String?

    private func importWallets() {
        importError = nil
        do {
            try model.importFromOctezClient()
        } catch {
            importError = error.localizedDescription
        }
    }

    private var hasOctezWallet: Bool { model.importableWalletCount > 0 }

    var body: some View {
        VStack(spacing: 20) {
            Spacer()
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .scaledToFit()
                .frame(width: 96, height: 96)
            Text("Welcome to Signet, a Tezos Wallet for the Mac.")
                .font(.title3.weight(.semibold))
                .multilineTextAlignment(.center)
            Text("How would you like to start?")
                .font(.callout)
                .foregroundStyle(.secondary)

            VStack(spacing: 10) {
                StartOption(
                    title: "Create a new account",
                    detail: "Generate a fresh key on this Mac, protected with a password.",
                    symbol: "plus.circle",
                    prominent: true
                ) { model.isPresentingCreateWallet = true }
                    .keyboardShortcut("n", modifiers: .command)
                StartOption(
                    title: "Import an existing account",
                    detail: "From a secret key or a recovery phrase of 12 to 24 words.",
                    symbol: "key.horizontal"
                ) { model.isPresentingImportAccount = true }
                    .keyboardShortcut("i", modifiers: [.command, .shift])
                StartOption(
                    title: "Connect a Ledger",
                    detail: "Use a key that stays on your hardware wallet.",
                    symbol: "lock.rectangle.stack"
                ) { model.isPresentingConnectLedger = true }
                    .keyboardShortcut("l", modifiers: [.command, .shift])
                StartOption(
                    title: "Connect a remote signer",
                    detail: "Use a key held by a remote signer such as octez-signer or Signatory.",
                    symbol: "server.rack"
                ) { model.isPresentingConnectRemoteSigner = true }
                if model.hasCamera {
                    StartOption(
                        title: "Import from QR code",
                        detail: "Scan a secret key or a recovery phrase with the camera.",
                        symbol: "qrcode.viewfinder"
                    ) { model.isPresentingScanQR = true }
                }
                if hasOctezWallet {
                    StartOption(
                        title: "Import your octez-client wallet",
                        detail: "Found \(model.importableWalletCount) \(model.importableWalletCount == 1 ? "account" : "accounts") in ~/.tezos-client. Copies the files into ~/.signet; octez-client keeps working.",
                        symbol: "square.and.arrow.down.on.square",
                        action: importWallets
                    )
                }
            }
            .frame(maxWidth: 440)

            if let importError {
                Text(importError)
                    .font(.callout)
                    .foregroundStyle(.red)
                    .multilineTextAlignment(.center)
            }
            Spacer()
        }
        .frame(maxWidth: .infinity)
    }
}

/// One of the ways to start on a cold boot: an icon, a title, a line of detail and a chevron.
private struct StartOption: View {
    let title: String
    let detail: String
    let symbol: String
    var prominent = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 14) {
                Image(systemName: symbol)
                    .font(.title2)
                    .frame(width: 32)
                    .foregroundStyle(prominent ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.secondary))
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.body.weight(.semibold))
                    Text(detail).font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.leading)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 10).fill(Color.secondary.opacity(prominent ? 0.14 : 0.08)))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(prominent ? Color.accentColor.opacity(0.6) : Color.secondary.opacity(0.3), lineWidth: 1))
            .contentShape(RoundedRectangle(cornerRadius: 10))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(title). \(detail)")
    }
}

#Preview("With wallets") {
    WalletHomeView(model: .preview())
}

#Preview("Empty") {
    WalletHomeView(model: WalletViewModel(wallets: [], chain: MockChainService()))
}
