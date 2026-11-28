import Foundation
import Testing
@testable import Signet

/// EVM calls from a tz account through Etherlink's gateway (EVM dApps): the dApp's request is
/// checked and converted exactly, the EVM-side hash is octez.js's, receipts parse, and the
/// call exists on Layer 2 services only.
struct EVMCallTests {
    @Test func takesADAppRequestAsItIsAndConvertsTheValueExactly() throws {
        let call = try EVMCall(to: "0xA52e14cfd6b809da2ac1f0d4243fa590618d081a", data: "0xDEADBEEF" + String(repeating: "11", count: 36), value: "0xde0b6b3a7640000")
        #expect(call.to == "0xa52e14cfd6b809da2ac1f0d4243fa590618d081a")
        #expect(call.data == "deadbeef" + String(repeating: "11", count: 36) && call.selector == "0xdeadbeef")
        #expect(call.mutez == 1_000_000 && call.tez == 1)
        let transfer = try EVMCall(to: "0x96b715c56bf7209a26766cccb39867532ef6376b", data: nil, value: "3000000000000000000")
        #expect(transfer.data.isEmpty && transfer.selector == nil && transfer.mutez == 3_000_000)
        #expect(try EVMCall(to: transfer.to, data: "0x", value: "0x0").mutez == 0)
        #expect(try EVMCall.mutez(fromWei: "0x" + String(repeating: "0", count: 63) + "0") == 0)
        #expect(try EVMCall.mutez(fromWei: "1000000000000") == 1)
    }

    @Test func refusesWhatTezosCannotCarry() {
        let to = "0xa52e14cfd6b809da2ac1f0d4243fa590618d081a"
        for bad in ["", "0x1234", String(to.dropFirst(2)), String(to.dropLast()), "tz1P8tYig9tpCKvH9JwBwiDviAmAUX3gPKkr", "0x" + String(repeating: "g", count: 40)] {
            #expect(throws: EVMCall.Problem.address) { try EVMCall(to: bad, data: nil, value: nil) }
        }
        for bad in ["0xdead", "0xdeadbee", "0xzz112233"] { #expect(throws: EVMCall.Problem.data) { try EVMCall(to: to, data: bad, value: nil) } }
        #expect(throws: EVMCall.Problem.dataTooLong) { try EVMCall(to: to, data: "0x" + String(repeating: "aa", count: EVMCall.calldataLimit + 1), value: nil) }
        // 1 wei, half a mutez: never rounded.
        for bad in ["1", "0x1", "1500000000000", "0x" + String(repeating: "f", count: 64)] {
            #expect(throws: (any Error).self) { try EVMCall(to: to, data: nil, value: bad) }
        }
        #expect(throws: EVMCall.Problem.finerThanMutez) { try EVMCall(to: to, data: nil, value: "1500000000000") }
        #expect(throws: EVMCall.Problem.valueTooLarge) { try EVMCall(to: to, data: nil, value: "1" + String(repeating: "0", count: 40)) }
        for bad in ["", "-1", "1.5", "0x", "0xg", "1e18"] { #expect(throws: EVMCall.Problem.value) { try EVMCall(to: to, data: nil, value: bad) } }
    }

    /// octez.js's documented vector, and an operation from the Previewnet spike whose receipt the
    /// EVM node served under this hash.
    @Test func theEVMSideHashIsOctezJsOwn() {
        #expect(EVMCall.transactionHash(forOperation: "oneDGhZacw99EEFaYDTtWfz5QEhUW3PPVFsHa7GShnLPuDn7gSd") == "0x9e3d2459fac9713cf0ad82b503e7d050167c942ee8ff4bf689a8986216066a50")
        #expect(EVMCall.transactionHash(forOperation: "opJ4jkrouJSo5hQurnufoBdLemo83teRexTLPbWj6TmireVtDHb") == "0xaaae42170410e890a0d1af301c36e11ada873554221901a3c35755e62a732a7f")
        #expect(EVMCall.transactionHash(forOperation: "tz1P8tYig9tpCKvH9JwBwiDviAmAUX3gPKkr") == nil)
        #expect(EVMCall.transactionHash(forOperation: "not base58") == nil)
    }

    @Test func receiptsAndQuantitiesParse() throws {
        let json = #"{"transactionHash":"0xAAAE42170410e890a0d1af301c36e11ada873554221901a3c35755e62a732a7f","blockNumber":"0x1e0e68","from":"0xaf8b1b516d55d6289cdd535520e487b259fb7dff","status":"0x1","logs":[{"address":"0xA52e14cfd6b809da2ac1f0d4243fa590618d081a","topics":[],"data":"0x00ff"}]}"#
        let receipt = try EVMNode.receipt(from: try JSONSerialization.jsonObject(with: Data(json.utf8)))
        #expect(receipt.succeeded && receipt.blockNumber == 0x1e0e68 && receipt.from == "0xaf8b1b516d55d6289cdd535520e487b259fb7dff")
        #expect(receipt.logs == [EVMNode.Log(address: "0xa52e14cfd6b809da2ac1f0d4243fa590618d081a", topics: [], data: "0x00ff")])
        #expect(throws: EVMNode.Failure.badReply) { try EVMNode.receipt(from: ["status": "0x1"]) }
        #expect(try EVMNode.decimal(fromQuantity: "0x29a2241af62c0000") == "3000000000000000000")
        #expect(try EVMNode.decimal(fromQuantity: "0x0") == "0")
    }

    @Test func eachEtherlinkNetworkNamesItsEVMSide() throws {
        #expect(Network.mainnet.l2EVMChainID == 42793 && Network.shadownet.l2EVMChainID == 127823 && Network.shadownetPreviewnet.l2EVMChainID == 128064)
        let previewnet = try #require(Network.shadownetPreviewnet.layer2)
        #expect(previewnet.l2EVMRPCURL?.host() == "evm.previewnet.tezosx.nomadic-labs.com" && previewnet.l2EVMChainID == 128064)
        #expect(Network.bakingnet.l2EVMChainID == nil && Network.custom.l2EVMRPCURL == nil)
    }

    @Test func onlyALayer2ServiceMakesEVMCalls() async throws {
        let wallet = Wallet(alias: "a", address: Address("tz1P8tYig9tpCKvH9JwBwiDviAmAUX3gPKkr"), scheme: .tz1, publicKey: "edpkuBknW28nW72KG6RoHtYW7p12T6GKc7nAbwYX5m8Wd9sDVC9yav", keyKind: .unencrypted)
        let call = try EVMCall(to: "0xa52e14cfd6b809da2ac1f0d4243fa590618d081a", data: "0xdeadbeef", value: nil)
        await #expect(throws: ChainError.notALayer2Service) { try await TaquitoChainService(network: .shadownet).estimateEVMCall(from: wallet, call: call) }
        let estimate = try await MockChainService().estimateEVMCall(from: wallet, call: call)
        #expect(estimate.limits != nil && estimate.fee > 0)
    }
}
