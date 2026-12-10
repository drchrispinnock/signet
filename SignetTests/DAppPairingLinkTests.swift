import Foundation
import Testing
@testable import Signet

struct DAppPairingLinkTests {
    @Test func parsesTheBeaconDesktopLinkShape() throws {
        // What the dApp's wallet list opens: deepLink + "?type=tzip10&data=" + payload.
        #expect(DAppPairingLink.code(from: URL(string: "signet://?type=tzip10&data=3NDiBB3dPSCeiHnjoaHprF")!) == "3NDiBB3dPSCeiHnjoaHprF")
        #expect(DAppPairingLink.code(from: URL(string: "signet://pair?data=abc&type=TZIP10")!) == "abc")
        #expect(DAppPairingLink.code(from: URL(string: "signet://?type=tzip10&data=a%2Bb%3D")!) == "a+b=")
        #expect(DAppPairingLink.code(from: URL(string: "signet://?type=other&data=abc")!) == nil)
        #expect(DAppPairingLink.code(from: URL(string: "signet://?type=tzip10")!) == nil)
        #expect(DAppPairingLink.code(from: URL(string: "https://example.com/?type=tzip10&data=abc")!) == nil)
        let roundTrip = DAppPairingLink.url(for: "xyz+1")
        #expect(roundTrip.scheme == "signet")
        #expect(DAppPairingLink.code(from: roundTrip) == "xyz+1")
    }

    /// A browser link pairs straight away: no sheet opens, the dashboard shows the wait.
    @Test @MainActor func incomingLinkPairsWithoutOpeningASheet() async {
        let model = WalletViewModel(wallets: WalletViewModel.sampleWallets, chain: MockChainService())
        let paired = PairedCodes()
        model.pairDAppOverride = { code in await paired.add(code); return "Teia" }
        model.handleIncomingURL(URL(string: "signet://?type=tzip10&data=CODE123")!)
        #expect(await paired.waitFor(1) == ["CODE123"])
        #expect(!model.isPresentingConnectDApp)
        for _ in 0..<100 where model.dappConnecting?.name == nil { try? await Task.sleep(for: .milliseconds(10)) }
        #expect(model.dappConnecting?.name == "Teia")
        #expect(model.dappConnecting?.phase == .waiting)
        model.dappConnecting = nil
        model.handleIncomingURL(URL(string: "signet://?nope=1")!)
        #expect(model.errorMessage?.contains("understand") == true)
    }
}

/// The codes a test's pairing seam was handed, in order.
actor PairedCodes {
    private(set) var codes: [String] = []
    func add(_ code: String) { codes.append(code) }
    func waitFor(_ count: Int) async -> [String] {
        for _ in 0..<200 where codes.count < count { try? await Task.sleep(for: .milliseconds(10)) }
        return codes
    }
}
