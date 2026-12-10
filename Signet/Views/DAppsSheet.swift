import SwiftUI

/// The one place for dApps: paste a pairing code of either kind and see every connection.
/// Octez Connect (Tezos) and WalletConnect (EVM dApps on the Layer 2) codes look nothing alike,
/// so Signet tells them apart itself (`DAppCodeKind`) and nobody has to know which a dApp uses.
/// Pairing hands over to the dashboard, which shows the wait until the dApp's request opens.
struct DAppsSheet: View {
    @Bindable var model: WalletViewModel
    @Environment(\.dismiss) private var dismiss
    @State private var code = ""
    @State private var isPairing = false
    @State private var error: String?

    private var dapps: DAppConnectionManager { model.dapps }
    private var walletConnect: WalletConnectManager { model.walletConnect }

    /// One connection in the list, whichever protocol it came through.
    private struct Row: Identifiable {
        let id: String
        let name: String
        let icon: URL?
        let layer: String
        let detail: String
        let disconnect: () async -> Void
    }

    private var rows: [Row] {
        let tezos = dapps.permissions.map { permission in
            Row(id: "oc-\(permission.id)", name: permission.appName, icon: permission.appIcon,
                layer: permission.networkType.hasPrefix("tezosx") ? Brand.l2 : "Tezos",
                detail: "\(walletName(for: permission.address)) · \(permission.networkType) · \(permission.scopes.joined(separator: ", "))",
                disconnect: { await dapps.disconnect(permission) })
        }
        let evm = walletConnect.sessions.map { session in
            Row(id: "wc-\(session.id)", name: session.peer.name, icon: session.peer.icons.first.flatMap(URL.init(string:)),
                layer: "\(Brand.l2) EVM", detail: sessionDetail(session),
                disconnect: { await walletConnect.disconnect(session) })
        }
        return tezos + evm
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text("dApps").font(.title2.weight(.semibold))
                Spacer()
                HStack(spacing: 6) {
                    Circle().fill(dapps.isStarted ? .green : (dapps.lastError == nil ? .gray : .red)).frame(width: 8, height: 8)
                    Text(dapps.isStarted ? "Connected to the relay" : (dapps.lastError == nil ? "Starting…" : "Octez Connect failed"))
                        .font(.caption).foregroundStyle(.secondary)
                }
                .help(dapps.lastError ?? "Signet is listening for Tezos dApps")
            }
            if let failure = dapps.lastError, !dapps.isStarted {
                Text(failure).font(.callout).foregroundStyle(.red)
                Button("Try again") { Task { await dapps.restart() } }
            }

            Form {
                Section {
                    // Masked like a password: whoever holds the code can pair their own wallet
                    // with that dApp session, so it should not sit readable on screen.
                    SecureField("Pairing code", text: $code, prompt: Text("Paste the code from the dApp"))
                        .font(.callout.monospaced())
                        .autocorrectionDisabled()
                        .onSubmit { connect() }
                    Text("In the dApp, choose Signet, Octez Connect, Beacon or WalletConnect, and copy the pairing code (for Octez Connect, under “Pair wallet on another device”). Signet works out which kind it is. A link from the dApp in your browser connects without this window.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    HStack {
                        if isPairing { ProgressView().controlSize(.small) }
                        if let error { Text(error).font(.callout).foregroundStyle(.red) }
                        Spacer()
                        Button("Connect") { connect() }
                            .buttonStyle(.borderedProminent)
                            .disabled(code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isPairing)
                    }
                }

                Section("Connected dApps") {
                    if rows.isEmpty {
                        Text("None yet.").foregroundStyle(.secondary)
                    } else {
                        ForEach(rows) { row in
                            HStack(spacing: 10) {
                                DAppIconView(url: row.icon, size: 28)
                                VStack(alignment: .leading, spacing: 2) {
                                    HStack(spacing: 6) {
                                        Text(row.name)
                                        Text(row.layer)
                                            .font(.caption2.weight(.medium))
                                            .padding(.horizontal, 6).padding(.vertical, 1)
                                            .background(Capsule().fill(.quaternary))
                                    }
                                    Text(row.detail).font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                Button("Disconnect") { Task { await row.disconnect() } }
                            }
                        }
                        Button("Disconnect all", role: .destructive) { Task { await disconnectAll() } }
                    }
                }
            }
            .formStyle(.grouped)
            .frame(height: 380)

            HStack {
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 540)
        .task {
            await dapps.reloadPermissions()
            await walletConnect.refresh()
        }
    }

    private func walletName(for address: String) -> String {
        model.wallets.first { $0.address.value == address }?.alias ?? Address(address).shortened()
    }

    private func sessionDetail(_ session: WalletConnect.Session) -> String {
        let account = model.wallets.first { $0.address.value == session.account }?.alias ?? session.account
        let chain = model.walletConnectChains.first { $0.chainID == session.chain }?.name ?? "chain \(session.chain)"
        let host = session.peer.host.map { "\($0) · " } ?? ""
        return "\(host)\(account) as \((try? EVMAddress(session.alias))?.shortened ?? session.alias) · \(chain)"
    }

    /// Pairs, then steps aside: the dashboard shows the wait, and the dApp's request is the next
    /// sheet. A code refused at once keeps the sheet up with the reason.
    private func connect() {
        guard !isPairing, !code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        isPairing = true
        error = nil
        Task {
            defer { isPairing = false }
            do {
                try await model.startPairing(code)
                code = ""
                dismiss()
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    private func disconnectAll() async {
        await dapps.disconnectAll()
        for session in walletConnect.sessions { await walletConnect.disconnect(session) }
    }
}

/// dApp icon or a generic placeholder.
struct DAppIconView: View {
    let url: URL?
    var size: CGFloat = 44

    var body: some View {
        Group {
            if let url {
                RemoteImage(urls: [url]) { image in
                    Image(nsImage: image).resizable().scaledToFit()
                } placeholder: { _ in placeholder }
            } else {
                placeholder
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: size * 0.22))
    }

    private var placeholder: some View {
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.22).fill(.quaternary)
            Image(systemName: "globe").font(.system(size: size * 0.5)).foregroundStyle(.secondary)
        }
    }
}
