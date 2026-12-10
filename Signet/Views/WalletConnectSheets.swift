import SwiftUI

/// Pair with an EVM dApp by pasting (or scanning) its WalletConnect code, and manage sessions.
/// The account acts on Etherlink's EVM side as its alias; every transaction and signature the
/// dApp asks for comes up in `WalletConnectRequestSheet` for approval.
struct WalletConnectSheet: View {
    @Bindable var model: WalletViewModel
    @Environment(\.dismiss) private var dismiss
    @State private var code = ""
    @State private var message: String?
    @State private var isError = false

    private var manager: WalletConnectManager { model.walletConnect }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 10) {
                Image(Brand.l2Logo).resizable().scaledToFit().frame(width: 32, height: 32)
                VStack(alignment: .leading, spacing: 2) {
                    Text("EVM dApps").font(.title2.weight(.semibold))
                    Text("WalletConnect, on \(Brand.l2)'s EVM side").font(.callout).foregroundStyle(.secondary)
                }
            }
            if !manager.isConfigured {
                Label("This build of Signet has no WalletConnect project id, so it cannot reach the WalletConnect relay.", systemImage: "exclamationmark.triangle")
                    .font(.callout).foregroundStyle(.orange)
            } else if !model.canUseWalletConnect {
                Label("Turn on Layer 2 for Mainnet or Shadownet in Networks to use EVM dApps.", systemImage: "info.circle")
                    .font(.callout).foregroundStyle(.secondary)
            }

            Form {
                Section {
                    // Masked like the Octez Connect code: whoever holds it can answer the dApp.
                    SecureField("WalletConnect code", text: $code, prompt: Text("Paste the wc: code from the dApp"))
                        .font(.callout.monospaced())
                        .autocorrectionDisabled()
                    Text("In the dApp choose WalletConnect, then copy the link under the QR code (or scan the code with Scan QR code). The dApp sees your account as its \(Brand.l2) EVM address.")
                        .font(.callout).foregroundStyle(.secondary)
                    HStack {
                        if manager.isPairing { ProgressView().controlSize(.small) }
                        if let message { Text(message).font(.callout).foregroundStyle(isError ? .red : .secondary) }
                        Spacer()
                        Button("Connect") { pair(code) }
                            .buttonStyle(.borderedProminent)
                            .disabled(code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || manager.isPairing || !manager.isConfigured)
                    }
                }

                Section("Connected EVM dApps") {
                    if manager.sessions.isEmpty {
                        Text("None yet.").foregroundStyle(.secondary)
                    } else {
                        ForEach(manager.sessions) { session in
                            HStack(spacing: 10) {
                                DAppIconView(url: session.peer.icons.first.flatMap(URL.init(string:)), size: 28)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(session.peer.name)
                                    Text(sessionDetail(session)).font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                Button("Disconnect") { Task { await manager.disconnect(session) } }
                            }
                        }
                    }
                }
            }
            .formStyle(.grouped)
            .frame(height: 340)

            HStack {
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 520)
        .onAppear {
            if let pending = model.pendingWalletConnectURI {
                model.pendingWalletConnectURI = nil
                code = pending
                pair(pending)
            }
        }
        // A proposal opens its own sheet, and only one sheet can be up: make way for it.
        .onChange(of: manager.proposals.count) { _, count in if count > 0 { dismiss() } }
    }

    private func sessionDetail(_ session: WalletConnect.Session) -> String {
        let account = model.wallets.first { $0.address.value == session.account }?.alias ?? session.account
        let chain = model.walletConnectChains.first { $0.chainID == session.chain }?.name ?? "chain \(session.chain)"
        let host = session.peer.host.map { "\($0) · " } ?? ""
        return "\(host)\(account) as \((try? EVMAddress(session.alias))?.shortened ?? session.alias) · \(chain)"
    }

    private func pair(_ text: String) {
        message = "Waiting for the dApp…"
        isError = false
        Task {
            do {
                try await manager.pair(text)
                message = "Paired. The dApp's request will open next."
            } catch {
                message = error.localizedDescription
                isError = true
            }
        }
    }
}

/// A dApp asks to connect: which account it gets, on which Etherlink chain.
struct WalletConnectProposalSheet: View {
    @Bindable var model: WalletViewModel
    let proposal: WalletConnect.Proposal
    @State private var accountID: String?
    @State private var chainID: Int?
    @State private var error: String?
    @State private var isWorking = false
    @State private var aliasState: AliasState = .checking
    @State private var linkEstimate: TransferEstimate?
    @State private var passphrase = ""

    /// Whether the account's EVM alias exists on the chosen Etherlink yet.
    enum AliasState: Equatable {
        case checking
        case linked
        case unlinked(fee: Decimal?, unfunded: Bool, problem: String?)
        case linking
        case awaitingUpgrade
        case unknown(String)
    }

    private var chains: [WalletConnectChain] { model.walletConnectChains.filter { proposal.requestedChains.contains($0.chainID) } }
    private var account: Wallet? { model.walletConnectAccounts.first { $0.id == accountID } }
    private var chain: WalletConnectChain? { chains.first { $0.chainID == chainID } ?? chains.first }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            WalletConnectHeader(metadata: proposal.metadata, title: "Connect to \(proposal.metadata.name)")
            if chains.isEmpty {
                Text(noChainText).font(.callout).foregroundStyle(.secondary)
            } else if model.walletConnectAccounts.isEmpty {
                Text("Signet has no tz1, tz2 or tz3 account it can sign for. Create or import one first.").font(.callout).foregroundStyle(.secondary)
            } else {
                Form {
                    Picker("Account", selection: $accountID) {
                        ForEach(model.walletConnectAccounts) { wallet in Text(wallet.alias).tag(Optional(wallet.id)) }
                    }
                    if chains.count > 1 {
                        Picker("Network", selection: $chainID) {
                            ForEach(chains) { chain in Text(chain.name).tag(Optional(chain.chainID)) }
                        }
                    } else if let chain = chains.first {
                        LabeledContent("Network", value: chain.name)
                    }
                    if let account {
                        LabeledContent("Seen as") {
                            Text((try? EVMAddress(EtherlinkAlias.address(for: account.address)))?.checksummed ?? "")
                                .font(.callout.monospaced()).textSelection(.enabled)
                        }
                        aliasNote
                    }
                }
                .formStyle(.grouped)
                .scrollDisabled(true)
                Text("The dApp will see this account's \(Brand.l2) EVM address. It can ask you to send transactions and sign messages; each one waits for your approval here. Transactions are paid in tez from the account on \(Brand.l2).")
                    .font(.callout).foregroundStyle(.secondary)
            }
            if let error { Text(error).font(.callout).foregroundStyle(.red) }
            HStack {
                if isWorking { ProgressView().controlSize(.small) }
                Spacer()
                Button("Reject", role: .cancel) {
                    Task { await model.walletConnect.reject(proposal, reply: chains.isEmpty ? .unsupportedChains : .userRejected) }
                }
                .keyboardShortcut(.cancelAction)
                .disabled(isWorking)
                if !chains.isEmpty && !model.walletConnectAccounts.isEmpty {
                    Button("Connect") { connect() }
                        .keyboardShortcut(.defaultAction)
                        .buttonStyle(.borderedProminent)
                        .disabled(isWorking || account == nil || aliasState == .awaitingUpgrade || aliasState == .linking)
                }
            }
        }
        .padding(20)
        .frame(width: 520)
        .onAppear {
            let usable = model.walletConnectAccounts
            accountID = usable.first { $0.id == model.selectedWallet?.id }?.id ?? usable.first?.id
            chainID = chains.first { $0.network.l2BaseName == model.network.name || $0.network.name.hasPrefix(model.network.name) }?.chainID ?? chains.first?.chainID
        }
        .task(id: "\(accountID ?? "")-\(chainID ?? 0)") { await checkAlias() }
    }

    /// An alias that does not exist on chain yet can sign in (the dApp checks an ERC-6492
    /// signature), but tez sent to it before it exists are stuck: say so, and offer the link.
    @ViewBuilder
    private var aliasNote: some View {
        let name = chain?.name ?? Brand.l2
        switch aliasState {
        case .checking:
            HStack(spacing: 6) { ProgressView().controlSize(.mini); Text("Checking this address on \(name)…").font(.callout).foregroundStyle(.secondary) }
        case .linked:
            Label("This address exists on \(name): tez sent to it reach the account.", systemImage: "checkmark.circle")
                .font(.callout).foregroundStyle(.green)
        case .unlinked(let fee, let unfunded, let problem):
            Label("This address does not exist on \(name) yet. The dApp can sign you in with it, but do not receive anything at it until it is linked: tez sent there before then would be stuck.", systemImage: "exclamationmark.triangle")
                .font(.callout).foregroundStyle(.orange)
            if unfunded {
                Text("Linking costs a small fee in tez on \(name), and this account has none there. Use Bridge… to move a little across, then link it here or in Receive.")
                    .font(.callout).foregroundStyle(.secondary)
            } else if let account, account.keyKind.canSign {
                if model.needsPassphrase(for: account) { PasswordField(model: model, wallet: account, text: $passphrase) }
                Button(fee.map { "Link to \(name) (fee \(AssetBalance.format($0, symbol: "tz")))" } ?? "Link to \(name)") { link() }
                    .disabled(fee == nil || (model.needsPassphrase(for: account) && passphrase.isEmpty) || isWorking)
            }
            if let problem { Text(problem).font(.callout).foregroundStyle(.red) }
        case .linking:
            HStack(spacing: 6) { ProgressView().controlSize(.mini); Text("Linking to \(name)…").font(.callout).foregroundStyle(.secondary) }
            if account?.keyKind == .ledger { LedgerPromptLabel(text: "Confirm the link on your Ledger…") }
        case .awaitingUpgrade:
            Label("\(name) has not upgraded to Etherlink 8.0 yet, and the upgrade changes this account's EVM address. Connect once it has.", systemImage: "xmark.octagon")
                .font(.callout).foregroundStyle(.red)
        case .unknown(let message):
            Text("Could not check this address on \(name): \(message)").font(.callout).foregroundStyle(.secondary)
        }
    }

    private func checkAlias() async {
        guard let account, let chain else { return }
        aliasState = .checking
        linkEstimate = nil
        do {
            switch try await model.walletConnectAliasStatus(for: account, on: chain) {
            case .linked: aliasState = .linked
            case .awaitingUpgrade: aliasState = .awaitingUpgrade
            case .unlinked:
                do {
                    let estimate = try await model.estimateWalletConnectLink(for: account, on: chain)
                    linkEstimate = estimate
                    aliasState = .unlinked(fee: estimate.fee, unfunded: false, problem: nil)
                } catch ChainError.cannotPayFee {
                    aliasState = .unlinked(fee: nil, unfunded: true, problem: nil)
                } catch {
                    aliasState = .unlinked(fee: nil, unfunded: false, problem: "The link cannot be estimated: \(error.localizedDescription)")
                }
            }
        } catch {
            aliasState = .unknown(error.localizedDescription)
        }
    }

    private func link() {
        guard let account, let chain, let linkEstimate else { return }
        let fee = linkEstimate.fee
        aliasState = .linking
        Task {
            do {
                try await model.linkForWalletConnect(account, on: chain, estimate: linkEstimate, passphrase: model.needsPassphrase(for: account) ? passphrase : nil)
                passphrase = ""
                await checkAlias()
            } catch ChainError.cannotPayFee {
                aliasState = .unlinked(fee: nil, unfunded: true, problem: nil)
            } catch {
                aliasState = .unlinked(fee: fee, unfunded: false, problem: error.localizedDescription)
            }
        }
    }

    private var noChainText: String {
        if model.walletConnectChains.isEmpty { return "Layer 2 is off for every network. Turn it on in Networks, then connect again." }
        let offered = model.walletConnectChains.map(\.name).joined(separator: " or ")
        return "\(proposal.metadata.name) does not offer \(offered). Choose \(Brand.l2) in the dApp's network list and connect again."
    }

    private func connect() {
        guard let account, let chainID = chainID ?? chains.first?.chainID else { return }
        isWorking = true
        error = nil
        Task {
            defer { isWorking = false }
            do { try await model.walletConnect.approve(proposal, account: account.address, chainID: chainID) }
            catch { self.error = error.localizedDescription }
        }
    }
}

/// A dApp's transaction or signing request, for approval.
struct WalletConnectRequestSheet: View {
    @Bindable var model: WalletViewModel
    let request: WalletConnectManager.PendingRequest
    @State private var estimate: TransferEstimate?
    @State private var estimateError: String?
    @State private var passphrase = ""
    @State private var error: String?
    @State private var isWorking = false
    @State private var showsData = false

    private var wallet: Wallet? { model.wallets.first { $0.address.value == request.account } }
    private var chain: WalletConnectChain? { model.walletConnectChains.first { $0.chainID == request.chain } }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            WalletConnectHeader(metadata: request.peer, title: title)
            Form {
                LabeledContent("Account") {
                    HStack(spacing: 6) {
                        Text(wallet?.alias ?? request.account)
                        Text((try? EVMAddress(request.alias))?.shortened ?? request.alias).font(.callout.monospaced()).foregroundStyle(.secondary)
                    }
                }
                LabeledContent("Network", value: chain?.name ?? "EVM chain \(request.chain) (Layer 2 off)")
                details
            }
            .formStyle(.grouped)
            .frame(maxHeight: 360)
            if let wallet, model.needsPassphrase(for: wallet) {
                PasswordField(model: model, wallet: wallet, text: $passphrase)
            }
            if isWorking, wallet?.keyKind == .ledger { LedgerPromptLabel() }
            if let error { Text(error).font(.callout).foregroundStyle(.red) }
            HStack {
                if isWorking { ProgressView().controlSize(.small) }
                Spacer()
                Button("Reject", role: .cancel) { Task { await model.rejectWalletConnect(request) } }
                    .keyboardShortcut(.cancelAction)
                    .disabled(isWorking)
                Button(approveTitle) { approve() }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
                    .disabled(!canApprove)
            }
        }
        .padding(20)
        .frame(width: 540)
        .task(id: request.id) {
            guard request.kind == .sendTransaction else { return }
            estimate = nil
            estimateError = nil
            do { estimate = try await model.estimateWalletConnect(request) } catch { estimateError = error.localizedDescription }
        }
    }

    private var title: String {
        switch request.kind {
        case .sendTransaction: (request.data ?? "").isEmpty ? "Send tez" : "Contract call"
        case .personalSign: "Sign a message"
        case .signTypedData: "Sign typed data"
        }
    }

    private var approveTitle: String {
        if request.kind == .sendTransaction { return "Approve and Send" }
        return "Sign"
    }

    private var canApprove: Bool {
        guard !isWorking, wallet != nil, chain != nil else { return false }
        if let wallet, model.needsPassphrase(for: wallet), passphrase.isEmpty { return false }
        switch request.kind {
        case .sendTransaction: return estimate != nil
        case .personalSign, .signTypedData: return (try? model.walletConnectDigest(request)) != nil
        }
    }

    @ViewBuilder
    private var details: some View {
        switch request.kind {
        case .sendTransaction:
            if let call = request.call { transactionDetails(call) } else { Text("Signet cannot read this transaction.").font(.callout).foregroundStyle(.red) }
        case .personalSign:
            Text(Self.readable(request.messageBytes ?? Data())).font(.callout.monospaced()).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
            Text("A sign-in or message signature. It moves no tez, but a dApp may treat it as your agreement.").font(.caption).foregroundStyle(.secondary)
        case .signTypedData:
            if let name = request.domainName { LabeledContent("For", value: name) }
            if let contract = request.verifyingContract { LabeledContent("Contract") { Text(contract).font(.callout.monospaced()).textSelection(.enabled) } }
            if let type = request.primaryType { LabeledContent("Type", value: type) }
            Text(Self.pretty(typedData: request.typedData ?? "")).font(.caption.monospaced()).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
            Text("Typed data can authorise spending (a permit or an order). Read it before signing.").font(.caption).foregroundStyle(.orange)
            if let reason = digestProblem { Text(reason).font(.callout).foregroundStyle(.red) }
        }
    }

    @ViewBuilder
    private func transactionDetails(_ call: EVMCall) -> some View {
            LabeledContent("To") { Text((try? EVMAddress(call.to))?.checksummed ?? call.to).font(.callout.monospaced()).textSelection(.enabled) }
            LabeledContent("Amount", value: AssetBalance.format(call.tez, symbol: "tz"))
            if let selector = call.selector {
                LabeledContent("Function", value: selector).font(.callout.monospaced())
                DisclosureGroup("Call data (\(call.data.count / 2) bytes)", isExpanded: $showsData) {
                    Text(String(call.data.prefix(4096)) + (call.data.count > 4096 ? "…" : ""))
                        .font(.caption.monospaced()).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                }
                Text("Signet cannot read what this call does. Approve it only if you trust the dApp.").font(.caption).foregroundStyle(.secondary)
            }
            if let estimate {
                LabeledContent("Fee", value: AssetBalance.format(estimate.fee, symbol: "tz"))
                LabeledContent("Total", value: AssetBalance.format(estimate.total, symbol: "tz")).fontWeight(.semibold)
            } else if let estimateError {
                Text(estimateError).font(.callout).foregroundStyle(.red)
            } else {
                HStack(spacing: 6) { ProgressView().controlSize(.mini); Text("Simulating on \(Brand.l2)…").font(.callout).foregroundStyle(.secondary) }
            }
    }

    private var digestProblem: String? {
        do { _ = try model.walletConnectDigest(request); return nil } catch { return error.localizedDescription }
    }

    static func readable(_ message: Data) -> String {
        if let text = String(data: message, encoding: .utf8), !text.unicodeScalars.contains(where: { $0.properties.generalCategory == .control && $0 != "\n" && $0 != "\t" && $0 != "\r" }) {
            return text
        }
        return "0x" + message.hexString
    }

    /// The typed data's message, pretty-printed for reading.
    static func pretty(typedData: String) -> String {
        guard let object = try? JSONSerialization.jsonObject(with: Data(typedData.utf8)) as? [String: Any], let message = object["message"],
              let data = try? JSONSerialization.data(withJSONObject: message, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes, .fragmentsAllowed]) else { return "" }
        return String(decoding: data, as: UTF8.self)
    }

    private func approve() {
        isWorking = true
        error = nil
        Task {
            defer { isWorking = false }
            do {
                switch request.kind {
                case .sendTransaction:
                    guard let estimate else { return }
                    _ = try await model.approveWalletConnect(request, estimate: estimate, passphrase: passphrase.isEmpty ? nil : passphrase)
                default:
                    _ = try await model.signWalletConnect(request, passphrase: passphrase.isEmpty ? nil : passphrase)
                }
            } catch WalletConnectError.unknownOutcome(let hash) {
                // Signed and maybe included: never offer to sign it again.
                await model.walletConnect.respondError(request, .internalError(WalletConnectError.unknownOutcome(hash).localizedDescription))
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}

/// The dApp's icon, the title and the dApp's claimed name and host.
struct WalletConnectHeader: View {
    let metadata: WalletConnect.Metadata
    let title: String

    var body: some View {
        HStack(spacing: 12) {
            DAppIconView(url: metadata.icons.first.flatMap(URL.init(string:)), size: 44)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.title2.weight(.semibold)).lineLimit(1)
                HStack(spacing: 6) {
                    if let host = metadata.host { Text(host).font(.callout) }
                    Text("Not verified").font(.caption).foregroundStyle(.secondary)
                        .help("WalletConnect does not prove which site is asking: any dApp can claim any name.")
                }
            }
        }
    }
}
