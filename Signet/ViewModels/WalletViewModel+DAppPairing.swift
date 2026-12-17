import Foundation

/// A dApp connection under way outside the dApps sheet, as the dashboard shows it.
struct DAppConnecting: Equatable, Sendable {
    enum Phase: Equatable, Sendable {
        /// Paired; waiting for the dApp's first request over the relay.
        case waiting
        /// Pairing failed, or the dApp never asked for anything.
        case failed(String)
    }

    /// The dApp's name once Octez Connect has read it from the code; WalletConnect codes carry none.
    var name: String?
    var phase: Phase
    /// Tells one attempt from the next, so an old attempt's watcher cannot touch a newer one.
    let attempt: UUID

    var text: String {
        switch phase {
        case .waiting: "Connecting to \(name ?? "the dApp")… its request will open here."
        case .failed(let why): why
        }
    }
}

/// What kind of dApp a pairing code is for. The two protocols' codes cannot be mistaken for
/// each other: WalletConnect's are `wc:` URIs, Octez Connect's base58check over JSON.
enum DAppCodeKind: Equatable, Sendable {
    case octezConnect
    case walletConnect

    init(_ code: String) {
        self = WalletConnect.looksLike(code.trimmingCharacters(in: .whitespacesAndNewlines)) ? .walletConnect : .octezConnect
    }
}

extension WalletViewModel {
    /// How long the dashboard waits for a paired dApp's first request before saying so.
    static let dappFirstRequestWait: Duration = .seconds(90)

    /// Starts pairing with whichever kind of dApp `code` is for. Problems known at once (no
    /// account that could answer it, WalletConnect unavailable, a malformed code, the relay
    /// refusing) are thrown; afterwards the dashboard shows the wait (`dappConnecting`) until the
    /// dApp's first request opens its sheet.
    func startPairing(_ code: String) async throws {
        let code = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !code.isEmpty else { return }
        let kind = DAppCodeKind(code)
        try checkCanPair(kind)
        let attempt = UUID()
        dappConnecting = DAppConnecting(name: nil, phase: .waiting, attempt: attempt)
        do {
            let name = try await pair(code, kind: kind)
            guard dappConnecting?.attempt == attempt else { return }
            dappConnecting?.name = name
        } catch {
            if dappConnecting?.attempt == attempt { dappConnecting = nil }
            throw error
        }
        Task { await watchFirstRequest(attempt: attempt, kind: kind) }
    }

    /// Pairs from a browser link or a scan: no sheet, any failure shown on the dashboard.
    func connectDApp(_ code: String) {
        Task {
            do { try await startPairing(code) }
            catch { dappConnecting = DAppConnecting(name: nil, phase: .failed(error.localizedDescription), attempt: UUID()) }
        }
    }

    /// Whether a code of this kind could be answered at all.
    func checkCanPair(_ kind: DAppCodeKind) throws {
        switch kind {
        case .octezConnect:
            guard wallets.contains(where: { $0.keyKind.canSign }) else {
                throw DAppPairingError.noAccount("A dApp asked to connect, but Signet has no account that can sign. Create or import one first.")
            }
        case .walletConnect:
            guard pairDAppOverride != nil || walletConnect.isConfigured else {
                throw DAppPairingError.unavailable("This build of Signet has no WalletConnect project id, so it cannot reach the WalletConnect relay.")
            }
            guard canUseWalletConnect else {
                throw DAppPairingError.unavailable("That is an EVM dApp on \(Brand.l2). Turn on Layer 2 for Mainnet or Shadownet in Networks, then connect again.")
            }
            guard !walletConnectAccounts.isEmpty else {
                throw DAppPairingError.noAccount("An EVM dApp needs a tz1, tz2 or tz3 account Signet can sign for. Create or import one first.")
            }
        }
    }

    private func pair(_ code: String, kind: DAppCodeKind) async throws -> String? {
        if let pairDAppOverride { return try await pairDAppOverride(code) }
        switch kind {
        case .octezConnect: return try await dapps.pair(code: code)
        case .walletConnect: try await walletConnect.pair(code); return nil
        }
    }

    /// Clears the dashboard's note when the dApp's first request arrives, or says what went wrong.
    private func watchFirstRequest(attempt: UUID, kind: DAppCodeKind) async {
        let clock = ContinuousClock()
        let deadline = clock.now + (dappFirstRequestWaitOverride ?? Self.dappFirstRequestWait)
        // A request the bridge refuses (or a relay error) only shows as a new `lastError`: say it
        // here rather than leave the dashboard waiting for a request that will never open.
        let errorBefore = dapps.lastError
        while clock.now < deadline {
            guard dappConnecting?.attempt == attempt else { return }
            switch kind {
            case .octezConnect:
                if dapps.current != nil { dappConnecting = nil; return }
                if case .failed(let why) = dapps.pairing {
                    dappConnecting?.phase = .failed(why)
                    return
                }
                if let error = dapps.lastError, error != errorBefore {
                    dappConnecting?.phase = .failed(error)
                    return
                }
            case .walletConnect:
                if walletConnect.current != nil { dappConnecting = nil; return }
            }
            try? await Task.sleep(for: .milliseconds(250))
        }
        guard dappConnecting?.attempt == attempt else { return }
        // The name is read first: an optional-chained assignment begins its write to
        // `dappConnecting` before the right-hand side runs, and reading it there too is a
        // simultaneous access, which crashed the app 90 s after pairing with a silent dApp.
        let name = dappConnecting?.name ?? "The dApp"
        dappConnecting?.phase = .failed("\(name) has not asked for anything yet. Connect again from the dApp if it is still waiting.")
    }
}

enum DAppPairingError: LocalizedError, Equatable {
    case noAccount(String)
    case unavailable(String)

    var errorDescription: String? {
        switch self {
        case .noAccount(let why), .unavailable(let why): why
        }
    }
}
