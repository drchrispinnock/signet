import Foundation
import Testing
@testable import Signet

/// The single dApps entry point: one code field for both protocols, pairing from links and scans
/// without a sheet, and the refusals known before anything is sent to a relay.
@Suite struct DAppsSheetTests {
    @Test func tellsTheTwoKindsOfCodeApart() {
        #expect(DAppCodeKind("wc:7f6e5d@2?relay-protocol=irn&symKey=00") == .walletConnect)
        #expect(DAppCodeKind("  wc:7f6e5d@2?relay-protocol=irn&symKey=00\n") == .walletConnect)
        #expect(DAppCodeKind("signet://wc?uri=wc%3A7f6e5d%402%3Frelay-protocol%3Dirn%26symKey%3D00") == .walletConnect)
        #expect(DAppCodeKind("3NiNnKTd1o2bSFk5Lmd4Pg5mRtSd") == .octezConnect)
    }

    @Test @MainActor func pairsEitherKindFromTheSameField() async throws {
        let model = WalletViewModel(wallets: WalletViewModel.sampleWallets, chain: MockChainService())
        let paired = PairedCodes()
        model.pairDAppOverride = { code in await paired.add(code); return "dApp" }
        try await model.startPairing("  OCTEZ-CODE  ")
        #expect(model.dappConnecting?.phase == .waiting)
        if model.canUseWalletConnect, model.walletConnectAccounts.count > 0 {
            try await model.startPairing("wc:abc@2?relay-protocol=irn&symKey=00")
            #expect(await paired.waitFor(2) == ["OCTEZ-CODE", "wc:abc@2?relay-protocol=irn&symKey=00"])
        } else {
            #expect(await paired.waitFor(1) == ["OCTEZ-CODE"])
        }
        model.dappConnecting = nil
    }

    @Test @MainActor func refusesACodeNoAccountCouldAnswer() async {
        let model = WalletViewModel(wallets: [], chain: MockChainService())
        model.pairDAppOverride = { _ in Issue.record("nothing should be paired"); return "" }
        await #expect(throws: DAppPairingError.self) { try await model.startPairing("OCTEZ-CODE") }
        await #expect(throws: DAppPairingError.self) { try await model.startPairing("wc:abc@2?relay-protocol=irn&symKey=00") }
        #expect(model.dappConnecting == nil)
    }

    /// From a link, a refusal lands on the dashboard rather than in a sheet.
    @Test @MainActor func aLinkThatCannotPairSaysSoOnTheDashboard() async {
        let model = WalletViewModel(wallets: [], chain: MockChainService())
        model.handleIncomingURL(URL(string: "signet://?type=tzip10&data=CODE123")!)
        for _ in 0..<200 where model.dappConnecting == nil { try? await Task.sleep(for: .milliseconds(10)) }
        guard case .failed(let why) = model.dappConnecting?.phase else { Issue.record("no failure shown"); return }
        #expect(why.contains("no account that can sign"))
        #expect(!model.isPresentingConnectDApp)
    }

    @Test @MainActor func aRelayRefusalKeepsNothingOnTheDashboard() async {
        struct Refused: Error {}
        let model = WalletViewModel(wallets: WalletViewModel.sampleWallets, chain: MockChainService())
        model.pairDAppOverride = { _ in throw Refused() }
        await #expect(throws: Refused.self) { try await model.startPairing("OCTEZ-CODE") }
        #expect(model.dappConnecting == nil)
    }

    /// Giving up on a silent dApp names it and does not crash: the line that says so once read
    /// `dappConnecting` while writing it, which the runtime aborts on.
    @Test @MainActor func aSilentDAppIsReportedByName() async {
        let model = WalletViewModel(wallets: WalletViewModel.sampleWallets, chain: MockChainService())
        model.pairDAppOverride = { _ in "Quiet dApp" }
        model.dappFirstRequestWaitOverride = .milliseconds(50)
        model.connectDApp("OCTEZ-CODE")
        for _ in 0..<500 {
            if case .failed = model.dappConnecting?.phase { break }
            try? await Task.sleep(for: .milliseconds(10))
        }
        guard case .failed(let why) = model.dappConnecting?.phase else { Issue.record("no failure shown"); return }
        #expect(why.hasPrefix("Quiet dApp has not asked for anything yet"))
    }
}
