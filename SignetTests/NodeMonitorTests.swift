import Foundation
import Testing
@testable import Signet

struct NodeMonitorTests {
    private func header(level: Int, ageSeconds: TimeInterval, now: Date) -> Data {
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime]
        let stamp = iso.string(from: now.addingTimeInterval(-ageSeconds))
        return Data("{\"level\": \(level), \"timestamp\": \"\(stamp)\", \"hash\": \"BL1\"}".utf8)
    }

    @Test func freshHeadIsGreen() {
        let now = Date()
        let status = NodeMonitor.evaluate(.success((header(level: 100, ageSeconds: 12, now: now), 200, 0.3)), now: now)
        guard case .healthy(let level, let age, let latency) = status else { Issue.record("expected healthy, got \(status)"); return }
        #expect(level == 100)
        #expect(abs(age - 12) < 1)
        #expect(latency == 0.3)
        #expect(status.light == .green)
    }

    @Test func staleHeadSlowReplyAndBadPayloadAreYellow() {
        let now = Date()
        let stale = NodeMonitor.evaluate(.success((header(level: 5, ageSeconds: 600, now: now), 200, 0.2)), now: now)
        #expect(stale.light == .yellow)
        #expect(stale.level == 5)
        #expect(stale.summary.contains("behind"))

        let slow = NodeMonitor.evaluate(.success((header(level: 7, ageSeconds: 5, now: now), 200, 6.0)), now: now)
        #expect(slow.light == .yellow)
        #expect(slow.summary.contains("slow"))

        let http = NodeMonitor.evaluate(.success((Data(), 503, 0.1)), now: now)
        #expect(http.light == .yellow)
        #expect(http.summary.contains("503"))

        let junk = NodeMonitor.evaluate(.success((Data("<html>".utf8), 200, 0.1)), now: now)
        #expect(junk.light == .yellow)
    }

    @Test func connectionFailureIsRed() {
        let status = NodeMonitor.evaluate(.failure(URLError(.cannotFindHost)), now: Date())
        #expect(status.light == .red)
        #expect(status.summary == "Node down")
        #expect(status.detail.hasPrefix("Cannot reach node"))
    }

    /// The Layer 2 monitor watches the Michelson node only while Layer 2 is on, and a reply
    /// from another chain is as bad as no reply.
    @MainActor @Test func layerTwoMonitorFollowsTheLayerTwoSetting() async {
        let head: @Sendable (String) -> Data = { chain in Data("{\"level\": 7, \"chain_id\": \"\(chain)\", \"timestamp\": \"\(ISO8601DateFormatter().string(from: Date()))\"}".utf8) }
        let monitor = NodeMonitor(network: Network.mainnet.l2On, layer: .two) { url in
            if url.host() == Network.mainnet.l2RPCURL?.host() { return (head(Network.mainnet.expectedL2ChainID!), 200, 0.1) }
            if url.host() == "l2.example.org" { return (head("NetXwrongchain"), 200, 0.1) }
            throw URLError(.timedOut)
        }
        #expect(monitor.endpoint == Network.mainnet.l2RPCURL)
        await monitor.checkNow()
        #expect(monitor.status.light == .green && monitor.status.level == 7)

        monitor.network = Network.mainnet.usingL2(enabled: false, node: Network.mainnet.l2RPCURL)
        #expect(monitor.endpoint == nil)
        await monitor.checkNow()
        #expect(monitor.status == .unknown)

        monitor.network = Network.mainnet.usingL2(enabled: true, node: URL(string: "https://l2.example.org")!)
        await monitor.checkNow()
        #expect(monitor.status.light == .red && monitor.status.detail.contains("NetXwrongchain"))
        monitor.stop()
    }

    @MainActor
    @Test func monitorPublishesProbeResultsAndFollowsNetworkChanges() async {
        let monitor = NodeMonitor(network: .mainnet) { url in
            if url.host() == Network.mainnet.rpcURL.host() {
                return (Data("{\"level\": 1, \"timestamp\": \"\(ISO8601DateFormatter().string(from: Date()))\"}".utf8), 200, 0.1)
            }
            throw URLError(.timedOut)
        }
        await monitor.checkNow()
        #expect(monitor.status.light == .green)

        monitor.network = .shadownet
        #expect(monitor.status == .unknown)
        await monitor.checkNow()
        #expect(monitor.status.light == .red)
        monitor.stop()
    }

    @Test(.tags(.network), .liveNetwork, .timeLimit(.minutes(1)))
    func mainnetIsReachable() async throws {
        let reply = try await NodeMonitor.urlSessionProbe(Network.mainnet.rpcURL.appendingPathComponent("chains/main/blocks/head/header"))
        let status = NodeMonitor.evaluate(.success(reply), now: Date())
        #expect(status.light != .red)
        #expect(status.level ?? 0 > 0)
    }
}


struct FaucetTests {
    @Test func testnetsHaveFaucetsAndMainnetDoesNot() {
        #expect(Network.mainnet.faucetURL == nil)
        for network in Network.all where !network.isMainnet && network.chain != "custom" {
            #expect(network.faucetURL?.host()?.contains("faucet") == true, Comment(rawValue: network.name))
        }
    }
}

struct NodeTextTests {
    @Test func bareHostsBecomeHTTPS() {
        #expect(Network.nodeURL(from: "rpc.tzbeta.net")?.absoluteString == "https://rpc.tzbeta.net")
        #expect(Network.nodeURL(from: " rpc.tzbeta.net/ ")?.absoluteString == "https://rpc.tzbeta.net")
        #expect(Network.nodeURL(from: "https://rpc.shadownet.teztnets.com")?.host() == "rpc.shadownet.teztnets.com")
        #expect(Network.nodeURL(from: "http://localhost:8732")?.absoluteString == "http://localhost:8732")
        #expect(Network.nodeURL(from: "node.example.org:8732/tezos")?.absoluteString == "https://node.example.org:8732/tezos")
        #expect(Network.nodeURL(from: "") == nil)
        #expect(Network.nodeURL(from: "not a host") == nil)
    }

    @Test func displayTextIsTheFullURL() {
        #expect(Network.mainnet.nodeDisplayText == "https://rpc.tzbeta.net")
        #expect(Network.custom.nodeDisplayText == "http://localhost:8732")
        #expect(Network.mainnet.usingNode(URL(string: "http://localhost:8732")!).nodeDisplayText == "http://localhost:8732")
    }
}

@MainActor
struct PerNetworkNodeTests {
    @Test func editsAnotherNetworksNodeWithoutSwitching() {
        let state = InMemoryAppStateStore()
        let model = WalletViewModel(wallets: WalletViewModel.sampleWallets, chain: MockChainService(), stateStore: state)
        #expect(model.network.name == "Mainnet")

        #expect(model.setNode("rpc.shadownet.example.org", for: .shadownet))
        #expect(model.network.name == "Mainnet")                       // still on mainnet
        #expect(model.nodeURL(for: .shadownet).host() == "rpc.shadownet.example.org")
        #expect(state.load().nodeURLs?["Shadownet"] == "https://rpc.shadownet.example.org")

        model.switchNetwork(to: .shadownet)                              // the saved node comes along
        #expect(model.network.rpcURL.host() == "rpc.shadownet.example.org")

        model.useDefaultNode(for: .shadownet)
        #expect(model.network.rpcURL == Network.shadownet.defaultRPCURL)
        #expect(state.load().nodeURLs?["Shadownet"] == nil)

        #expect(Network.all.contains { $0.name == "Custom" })
        #expect(model.setNode("node.mine.example:8732", for: .custom))
        #expect(model.nodeURL(for: .custom).absoluteString == "https://node.mine.example:8732")
        #expect(!model.setNode("not a host", for: .custom))
    }
}

@MainActor
struct NewHeadRefreshTests {
    final class Level: @unchecked Sendable {
        private let lock = NSLock()
        private var value = 100
        var current: Int { lock.withLock { value } }
        func set(_ v: Int) { lock.withLock { value = v } }
    }

    @Test func monitorReportsNewHeadsAfterTheFirst() async {
        let level = Level()
        let monitor = NodeMonitor(network: .mainnet) { _ in
            let stamp = ISO8601DateFormatter().string(from: Date())
            return (Data("{\"level\": \(level.current), \"timestamp\": \"\(stamp)\"}".utf8), 200, 0.1)
        }
        var seen: [Int] = []
        monitor.onNewHead = { seen.append($0) }
        await monitor.checkNow()          // first sighting: no callback
        await monitor.checkNow()          // same level: no callback
        level.set(101)
        await monitor.checkNow()
        level.set(103)
        await monitor.checkNow()
        #expect(seen == [101, 103])
    }
}

/// A node typed into Networks is asked which chain it serves before it is adopted.
struct NodeIdentityTests {
    private func reply(_ body: String, status: Int = 200) -> Result<(data: Data, status: Int, latency: TimeInterval), Error> {
        .success((Data(body.utf8), status, 0.1))
    }

    @Test func comparesTheChainIdWithThePinnedOne() {
        #expect(NodeMonitor.identity(reply("\"NetXdQprcVkpaWU\""), expectedChainID: "NetXdQprcVkpaWU") == .matches(chainID: "NetXdQprcVkpaWU"))
        #expect(NodeMonitor.identity(reply("\"NetXsqzbfFenSTS\""), expectedChainID: "NetXdQprcVkpaWU") == .mismatch(found: "NetXsqzbfFenSTS", expected: "NetXdQprcVkpaWU"))
        #expect(NodeMonitor.identity(reply("<html>"), expectedChainID: "NetXdQprcVkpaWU") == .unchecked(reason: "Unexpected reply from node"))
        #expect(NodeMonitor.identity(reply("\"not a chain id\""), expectedChainID: "NetXdQprcVkpaWU") == .unchecked(reason: "Unexpected reply from node"))
        #expect(NodeMonitor.identity(reply("", status: 503), expectedChainID: "NetXdQprcVkpaWU") == .unchecked(reason: "Node returned HTTP 503"))
        guard case .unchecked(let reason) = NodeMonitor.identity(.failure(URLError(.cannotConnectToHost)), expectedChainID: "NetXdQprcVkpaWU") else {
            Issue.record("a failed probe should be unchecked"); return
        }
        #expect(reason.hasPrefix("Cannot reach node"))
    }

    @Test func longLivedNetworksArePinnedAndTheOthersAreNot() {
        #expect(Network.mainnet.expectedChainID == "NetXdQprcVkpaWU")
        #expect(Network.shadownet.expectedChainID == "NetXsqzbfFenSTS")
        #expect(Network.bakingnet.expectedChainID == "NetXvNVUNbWHxGt")
        #expect(Network.ushuaianet.expectedChainID == "NetXpX8WSZkAZZA")
        #expect(Network.viennanet.expectedChainID == "NetXXGRzjzGYBK5")
        #expect(Network.weeklynet.expectedChainID == nil && Network.quantumnet.expectedChainID == nil && Network.custom.expectedChainID == nil)
    }

    @Test @MainActor func theModelAsksTheNodeBeforeItIsAdopted() async {
        let probe: NodeMonitor.Probe = { url in
            guard url.path.hasSuffix("/chains/main/chain_id") else { throw URLError(.badURL) }
            switch url.host() {
            case "right.example": return (Data("\"NetXsqzbfFenSTS\"".utf8), 200, 0.1)
            case "wrong.example": return (Data("\"NetXdQprcVkpaWU\"".utf8), 200, 0.1)
            default: throw URLError(.cannotConnectToHost)
            }
        }
        let model = WalletViewModel(wallets: [], chain: MockChainService(), nodeProbe: probe)
        let right = await model.checkNode("https://right.example", for: .shadownet)
        #expect(right == .matches(chainID: "NetXsqzbfFenSTS"))
        let wrong = await model.checkNode("https://wrong.example", for: .shadownet)
        #expect(wrong == .mismatch(found: "NetXdQprcVkpaWU", expected: "NetXsqzbfFenSTS"))
        // Custom and Weeklynet pin nothing, so the node is not even asked.
        let custom = await model.checkNode("https://down.example", for: .custom)
        let weekly = await model.checkNode("https://down.example", for: .weeklynet)
        #expect(custom == .unpinned && weekly == .unpinned)
        let down = await model.checkNode("https://down.example", for: .mainnet)
        guard case .unchecked = down else { Issue.record("an unreachable node is unchecked, got \(down)"); return }
        let junk = await model.checkNode("ftp://x", for: .mainnet)
        guard case .unchecked = junk else { Issue.record("a non-URL is unchecked, got \(junk)"); return }
        // Layer 2 compares with the Etherlink chain.
        let l2 = await model.checkNode("https://wrong.example", for: .shadownet, layer: .two)
        #expect(l2 == .mismatch(found: "NetXdQprcVkpaWU", expected: "NetXtLrzvQDobza"))
        // Asking changes nothing.
        #expect(model.nodeURL(for: .shadownet) == Network.shadownet.defaultRPCURL)
        #expect(model.network == .mainnet)
    }
}
