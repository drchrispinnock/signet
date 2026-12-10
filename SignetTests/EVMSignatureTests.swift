import Foundation
import Testing
@testable import Signet

/// Vectors from viem 2.x (`hashMessage`, `hashTypedData`, `encodeAbiParameters`); the mail
/// example is EIP-712's own.
struct EVMSignatureTests {
    @Test func hashesPersonalMessagesAsEIP191Says() {
        #expect(EVMSignature.personalMessageHash(Data("hello world".utf8)).hexString == "d9eba16ed0ecae432b71fe008c98cc872bb4cc214d3220a36f365326cf807d68")
    }

    @Test func hashesTheEIP712MailExample() throws {
        let json = #"{"types":{"EIP712Domain":[{"name":"name","type":"string"},{"name":"version","type":"string"},{"name":"chainId","type":"uint256"},{"name":"verifyingContract","type":"address"}],"Person":[{"name":"name","type":"string"},{"name":"wallet","type":"address"}],"Mail":[{"name":"from","type":"Person"},{"name":"to","type":"Person"},{"name":"contents","type":"string"}]},"primaryType":"Mail","domain":{"name":"Ether Mail","version":"1","chainId":1,"verifyingContract":"0xCcCCccccCCCCcCCCCCCcCcCccCcCCCcCcccccccC"},"message":{"from":{"name":"Cow","wallet":"0xCD2a3d9F938E13CD947Ec05AbC7FE734Df8DD826"},"to":{"name":"Bob","wallet":"0xbBbBBBBbbBBBbbbBbbBbbbbBBbBbbbbBbBbbBBbB"},"contents":"Hello, Bob!"}}"#
        let typed = try EIP712(json: json)
        #expect(try typed.hashStruct("EIP712Domain", typed.domain).hexString == "f2cee375fa42b42143804025fc449deafd50cc031ca257e0b194a650a912090f")
        #expect(try typed.hashStruct("Mail", typed.message).hexString == "c52c0ee5d84264471806290a3f2c4cecfc5490626bf912d01f240d7a274b371e")
        #expect(try typed.hash().hexString == "be609aee343fb3c4b28e1df9e632fca64fcfaede20f02e86244efddf30957bd2")
        #expect(typed.domainName == "Ether Mail")
        #expect(typed.domainChainID == 1)
        // Without EIP712Domain in types, the domain's own fields are used.
        let implicit = json.replacingOccurrences(of: #""EIP712Domain":[{"name":"name","type":"string"},{"name":"version","type":"string"},{"name":"chainId","type":"uint256"},{"name":"verifyingContract","type":"address"}],"#, with: "")
        #expect(try EIP712(json: implicit).hash().hexString == "be609aee343fb3c4b28e1df9e632fca64fcfaede20f02e86244efddf30957bd2")
    }

    @Test func hashesUintsIntsBytesArraysAndNestedStructs() throws {
        let json = #"{"domain":{"name":"Token","version":"1","chainId":42793,"verifyingContract":"0x1111111111111111111111111111111111111111","salt":"0x2222222222222222222222222222222222222222222222222222222222222222"},"types":{"EIP712Domain":[{"name":"name","type":"string"},{"name":"version","type":"string"},{"name":"chainId","type":"uint256"},{"name":"verifyingContract","type":"address"},{"name":"salt","type":"bytes32"}],"Permit":[{"name":"owner","type":"address"},{"name":"spender","type":"address"},{"name":"value","type":"uint256"},{"name":"nonce","type":"uint256"},{"name":"deadline","type":"uint256"},{"name":"ok","type":"bool"},{"name":"tag","type":"bytes32"},{"name":"data","type":"bytes"},{"name":"ids","type":"uint8[]"},{"name":"delta","type":"int256"},{"name":"legs","type":"Leg[]"}],"Leg":[{"name":"to","type":"address"},{"name":"amount","type":"uint128"}]},"primaryType":"Permit","message":{"owner":"0x2222222222222222222222222222222222222222","spender":"0x3333333333333333333333333333333333333333","value":"1000000000000000000000","nonce":7,"deadline":"0xffffffff","ok":true,"tag":"0xabababababababababababababababababababababababababababababababab","data":"0xdeadbeef","ids":[1,2,3],"delta":"-5","legs":[{"to":"0x4444444444444444444444444444444444444444","amount":"10"},{"to":"0x5555555555555555555555555555555555555555","amount":20}]}}"#
        #expect(try EIP712(json: json).hash().hexString == "0ad4bdcd92bad98663270f99a85d362feae08ac5cf50ac8e524b6375395b5c8f")
    }

    @Test func refusesNumbersThatDoNotFit() {
        #expect(throws: EIP712.Failure.self) { try EIP712.integer(.string("256"), bits: 8, signed: false, field: "x") }
        #expect(try! EIP712.integer(.string("255"), bits: 8, signed: false, field: "x").last == 255)
        #expect(try! EIP712.integer(.string("-128"), bits: 8, signed: true, field: "x").last == 0x80)
        #expect(throws: EIP712.Failure.self) { try EIP712.integer(.string("-129"), bits: 8, signed: true, field: "x") }
        #expect(throws: EIP712.Failure.self) { try EIP712.integer(.string("128"), bits: 8, signed: true, field: "x") }
        #expect(throws: EIP712.Failure.self) { try EIP712.integer(.string("-1"), bits: 8, signed: false, field: "x") }
        #expect(try! EIP712.integer(.string("-1"), bits: 256, signed: true, field: "x") == Data(repeating: 0xff, count: 32))
    }

    @Test func wrapsASignatureForAnAliasWithNoCodeYet() {
        let wrapped = EVMSignature.wrapForUnmaterializedAlias(signature: Data(repeating: 0x77, count: 64), account: "tz1VSUr8wwNhLAzempoch5d6hLRiTh8Cjcjb",
                                                              publicKey: "edpkuBknW28nW72KG6RoHtYW7p12T6GKc7nAbwYX5m8Wd9sDVC9yav")
        #expect(wrapped.hexString == "000000000000000000000000ff00000000000000000000000000000000000007000000000000000000000000000000000000000000000000000000000000006000000000000000000000000000000000000000000000000000000000000002000000000000000000000000000000000000000000000000000000000000000164bfe88b4b000000000000000000000000000000000000000000000000000000000000006000000000000000000000000000000000000000000000000000000000000000a00000000000000000000000000000000000000000000000000000000000000100000000000000000000000000000000000000000000000000000000000000000574657a6f730000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000024747a31565355723877774e684c417a656d706f6368356436684c5269546838436a636a620000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000366564706b75426b6e5732386e5737324b4736526f48745957377031325436474b63376e4162775958356d38576439734456433979617600000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000040777777777777777777777777777777777777777777777777777777777777777777777777777777777777777777777777777777777777777777777777777777776492649264926492649264926492649264926492649264926492649264926492")
    }

    @Test func takesTheRawBytesOutOfTezosSignatures() {
        let raw = Data((0..<64).map { UInt8($0) })
        for prefix in [[9, 245, 205, 134, 18], [13, 115, 101, 19, 63], [54, 240, 44, 52], [4, 130, 43]] as [[UInt8]] {
            let encoded = Base58.checkEncode(prefix: prefix, payload: [UInt8](raw))
            #expect(EVMSignature.rawSignature(encoded) == raw, "\(encoded.prefix(6))")
        }
        #expect(EVMSignature.rawSignature("tz1VSUr8wwNhLAzempoch5d6hLRiTh8Cjcjb") == nil)
    }
}
