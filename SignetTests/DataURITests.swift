#if canImport(AppKit)
import AppKit
#endif
import Foundation
import Testing
@testable import Signet

/// Fully on-chain NFTs carry their artwork inline as `data:` URIs; Signet shows them without
/// a request, and lists tokens whose artwork it cannot show rather than dropping them.
struct DataURITests {
    static let svg = #"<svg xmlns="http://www.w3.org/2000/svg" width="32" height="16"><rect width="32" height="16" fill="red"/></svg>"#
    static var svgBase64: String { "data:image/svg+xml;base64," + Data(svg.utf8).base64EncodedString() }

    @Test func parsesBase64PercentEncodedAndRawImages() throws {
        let base64 = try #require(DataURI.parse(Self.svgBase64))
        #expect(base64.mimeType == "image/svg+xml" && base64.data == Data(Self.svg.utf8))
        let percent = try #require(DataURI.parse("data:image/svg+xml;charset=utf-8," + Self.svg.addingPercentEncoding(withAllowedCharacters: .alphanumerics)!))
        #expect(percent.data == Data(Self.svg.utf8))
        let raw = try #require(DataURI.parse("data:image/svg+xml;utf8," + Self.svg))
        #expect(raw.data == Data(Self.svg.utf8))
        // Upper case, surrounding whitespace, unpadded and line-wrapped base64.
        let unpadded = Self.svgBase64.replacingOccurrences(of: "=", with: "")
        #expect(DataURI.parse("  DATA:IMAGE/SVG+XML;BASE64," + unpadded.dropFirst("data:image/svg+xml;base64,".count) + "\n")?.data == Data(Self.svg.utf8))
        // The canonical URL round-trips.
        let url = try #require(base64.url)
        #expect(DataURI(url: url) == base64)
        #expect(DataURI.imageURL(for: "data:image/svg+xml;utf8," + Self.svg) == url)
    }

    @Test func refusesWhatIsNotAnInlineImage() {
        for uri in [
            "data:text/html;base64,PGgxPmhpPC9oMT4=",
            "data:,hello",
            "data:image/svg+xml;base64,",
            "data:image/svg+xml;base64,!!!",
            "data:image/png;base64",
            "image/png;base64,AAAA",
            "https://example.org/a.png",
        ] {
            #expect(DataURI.parse(uri) == nil, "\(uri)")
        }
        let big = "data:image/png;base64," + Data(count: 101).base64EncodedString()
        #expect(DataURI.parse(big, maxBytes: 100) == nil)
        #expect(DataURI.parse(big, maxBytes: 101) != nil)
    }

    @Test func anInlineImageIsItsOwnSingleCandidate() throws {
        let urls = IPFS.candidateURLs(for: Self.svgBase64)
        #expect(urls.count == 1 && DataURI.isDataURL(urls[0]))
        #expect(IPFS.candidateURLs(for: "data:text/html;base64,PGgxPmhpPC9oMT4=").isEmpty)
    }

    @Test func loadsAnInlineSVGWithoutARequest() async throws {
        actor Count { var n = 0; func add() { n += 1 } }
        let count = Count()
        let loader = ImageLoader(fetch: { _ in await count.add(); return .unavailable })
        let image = await loader.image(for: IPFS.candidateURLs(for: Self.svgBase64), maxPixelSize: 100)
        #expect(image != nil)
        #expect(await count.n == 0)
        #expect(ImageLoader.cacheKey(for: try #require(DataURI.imageURL(for: Self.svgBase64))).count < 100)
    }

    @Test func listsOnChainNFTsAndOnesWhoseArtworkCannotBeShown() throws {
        let rows = try TzKTService.decode(Data("""
        [
          {"balance":"1","token":{"contract":{"address":"KT1A"},"tokenId":"1","standard":"fa2","metadata":{"name":"On chain","decimals":"0","displayUri":"\(Self.svgBase64)"}}},
          {"balance":"1","token":{"contract":{"address":"KT1A"},"tokenId":"2","standard":"fa2","metadata":{"name":"Artifact only","decimals":"0","artifactUri":"\(Self.svgBase64)"}}},
          {"balance":"1","token":{"contract":{"address":"KT1B"},"tokenId":"3","standard":"fa2","metadata":{"name":"Generative","decimals":"0","artifactUri":"data:text/html;base64,PGgxPmhpPC9oMT4="}}},
          {"balance":"1","token":{"contract":{"address":"KT1C"},"tokenId":"4","standard":"fa2","metadata":{"name":"No art","decimals":"0"}}}
        ]
        """.utf8))
        let nfts = TzKTService.nfts(from: rows)
        #expect(nfts.map(\.name) == ["On chain", "Artifact only", "Generative"])
        #expect(nfts[0].imageURLs.count == 1 && DataURI.isDataURL(nfts[0].imageURLs[0]))
        #expect(nfts[1].imageURLs.count == 1 && nfts[1].artifactURLs.count == 1)
        #expect(nfts[2].imageURLs.isEmpty && nfts[2].artifactURLs.isEmpty)
    }

    @Test func downloadsAnInlineArtifactWithoutARequest() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let rows = try TzKTService.decode(Data("""
        [{"balance":"1","token":{"contract":{"address":"KT1A"},"tokenId":"1","standard":"fa2","metadata":{"name":"On chain","decimals":"0","artifactUri":"\(Self.svgBase64)"}}}]
        """.utf8))
        let nft = try #require(TzKTService.nfts(from: rows).first)
        let downloader = NFTDownloader(directory: folder, fetch: { _ in throw URLError(.notConnectedToInternet) })
        let file = try await downloader.download(nft)
        #expect(file.pathExtension == "svg")
        #expect(try Data(contentsOf: file) == Data(Self.svg.utf8))
    }

    /// tz5iYZf1… holds BORING FACTORY pixels on Quantumnet (KT1C23mw…, tokens 21 and 22): the
    /// indexer has no metadata for them and their `token_info` carries the SVG inline.
    @Test(.tags(.network), .liveNetwork, .timeLimit(.minutes(1)))
    func showsQuantumnetOnChainPixels() async throws {
        let tzkt = TzKTService(baseURL: try #require(Network.quantumnet.tzktURL))
        let portfolio = try await tzkt.portfolio(for: Address("tz5iYZf12XaAdwNwAU4DKVd4wAuuj2ie5tAK"))
        let pixels = portfolio.nfts.filter { $0.contract == "KT1C23mw9xqzHBn7VHmnaYyFA8kpLiECQC5J" }
        #expect(pixels.count >= 2)
        let image = await ImageLoader().image(for: try #require(pixels.first).imageURLs)
        #expect(image != nil)
    }
}
