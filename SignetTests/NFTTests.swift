#if canImport(AppKit)
import AppKit
#endif
import Foundation
import Testing
@testable import Signet

struct IPFSTests {
    @Test(arguments: [
        ("ipfs://QmNrhZHUaEqxhyLfqoq1mtHSipkWHeT31LNHb1QEbDHgnc", "https://ipfs.filebase.io/ipfs/QmNrhZHUaEqxhyLfqoq1mtHSipkWHeT31LNHb1QEbDHgnc"),
        ("ipfs://QmXxvrULyrWH18e6kUinPNXt5PAwv6h7MPcmWbSw4DwDuP/?fxhash=opPk", "https://ipfs.filebase.io/ipfs/QmXxvrULyrWH18e6kUinPNXt5PAwv6h7MPcmWbSw4DwDuP/?fxhash=opPk"),
        ("https://gateway.pinata.cloud/ipfs/Qmaf8m2vtegsvoWybB2AL1wJ4Q79SwornWx8T7DbkYRhv9", "https://ipfs.filebase.io/ipfs/Qmaf8m2vtegsvoWybB2AL1wJ4Q79SwornWx8T7DbkYRhv9"),
        ("https://i.pinimg.com/originals/81/ec/8e/x.jpg", "https://i.pinimg.com/originals/81/ec/8e/x.jpg"),
    ])
    func rewritesToGateway(uri: String, expected: String) {
        #expect(IPFS.httpURL(for: uri)?.absoluteString == expected)
    }

    @Test func offersEveryGatewayForIPFSButOnlyOneForHTTPS() {
        let ipfs = IPFS.candidateURLs(for: "ipfs://QmNrhZHUaEqxhyLfqoq1mtHSipkWHeT31LNHb1QEbDHgnc")
        #expect(ipfs.count == IPFS.gateways.count)
        #expect(ipfs.map(\.host) == IPFS.gateways.map(\.host))
        #expect(IPFS.candidateURLs(for: "https://example.com/x.png").count == 1)
    }

    @Test func widensOtherGatewayURLsToOurs() {
        let subdomain = IPFS.candidateURLs(for: "https://bafybeigqka2ynrib6ytxku3nvakork5smsxni5xdqro56kd7ecsfos7z7a.ipfs.dweb.link/")
        #expect(subdomain.first?.absoluteString == "https://ipfs.filebase.io/ipfs/bafybeigqka2ynrib6ytxku3nvakork5smsxni5xdqro56kd7ecsfos7z7a")
        #expect(subdomain.count == IPFS.gateways.count + 1)
        #expect(subdomain.last?.host() == "bafybeigqka2ynrib6ytxku3nvakork5smsxni5xdqro56kd7ecsfos7z7a.ipfs.dweb.link")

        let path = IPFS.candidateURLs(for: "https://gateway.pinata.cloud/ipfs/Qmaf8m2vtegsvoWybB2AL1wJ4Q79SwornWx8T7DbkYRhv9")
        #expect(path.first?.absoluteString == "https://ipfs.filebase.io/ipfs/Qmaf8m2vtegsvoWybB2AL1wJ4Q79SwornWx8T7DbkYRhv9")
        #expect(path.count == IPFS.gateways.count)   // pinata is already one of ours
        #expect(IPFS.candidateURLs(for: "https://i.pinimg.com/originals/81/ec/8e/x.jpg").count == 1)
    }

    @Test func decodesSVGLogos() throws {
        let svg = Data(#"<svg xmlns="http://www.w3.org/2000/svg" width="40" height="40"><circle cx="20" cy="20" r="18" fill="purple"/></svg>"#.utf8)
        let image = try #require(ImageLoader.downsample(svg, maxPixelSize: 100))
        #expect(image.size.width > 0)
        #expect(ImageLoader.downsample(Data("not an image".utf8), maxPixelSize: 100) == nil)
    }

    @Test func rejectsOtherSchemes() {
        #expect(IPFS.httpURL(for: "data:image/png;base64,AAAA") == nil)
        #expect(IPFS.httpURL(for: "") == nil)
    }
}

struct NFTClassificationTests {
    static let fixture = """
    [
      { "balance": "1", "lastTime": "2026-10-21T16:48:10Z", "token": { "contract": { "address": "KT1RJ6PbjHpwc3M5rw5s2Nbmefwbuwbdxton" }, "tokenId": "634799", "standard": "fa2",
        "metadata": { "name": "United in Baking", "symbol": "OBJKT", "decimals": "0",
                      "thumbnailUri": "ipfs://QmXxvrULyrWH18e6kUinPNXt5PAwv6h7MPcmWbSw4DwDuP", "displayUri": "ipfs://QmNrhZHUaEqxhyLfqoq1mtHSipkWHeT31LNHb1QEbDHgnc", "artifactUri": "ipfs://Qmaf8m2vtegsvoWybB2AL1wJ4Q79SwornWx8T7DbkYRhv9",
                      "formats": [ { "uri": "ipfs://Qmaf8m2vtegsvoWybB2AL1wJ4Q79SwornWx8T7DbkYRhv9", "mimeType": "image/jpeg" } ] } } },
      { "balance": "20", "token": { "contract": { "address": "KT1F139Vd1mcqYejDnzQQkVQcQboPc4EUbqx" }, "tokenId": "0", "standard": "fa2",
        "metadata": { "name": "Captain Stake", "decimals": "0", "artifactUri": "ipfs://QmSowixsFjPYXBbZecwPvgEw7TrV4bm6DN7nfJQmNS1ccv",
                      "formats": [ { "uri": "ipfs://QmSowixsFjPYXBbZecwPvgEw7TrV4bm6DN7nfJQmNS1ccv", "mimeType": "image/png" } ] } } },
      { "balance": "1", "token": { "contract": { "address": "KT1GBZmSxmnKJXGMdMLbugPfLyUPmuLSMwKS" }, "tokenId": "143032", "standard": "fa2",
        "metadata": { "name": "captstake.tez", "decimals": "0", "symbol": "TD" } } },
      { "balance": "30000000000", "token": { "contract": { "address": "KT1FfjhvJZppBFQuUzNAdFPR1Z2jpD4XiXrF" }, "tokenId": "0", "standard": "fa2",
        "metadata": { "name": "Aubergine", "decimals": "6", "symbol": "GINE", "thumbnailUri": "https://gateway.pinata.cloud/ipfs/Qmaf8m2vtegsvoWybB2AL1wJ4Q79SwornWx8T7DbkYRhv9" } } },
      { "balance": "1", "token": { "contract": { "address": "KT1video" }, "tokenId": "7", "standard": "fa2",
        "metadata": { "name": "Clip", "decimals": "0", "artifactUri": "ipfs://Qmb9QUXYn1PW8e7E2CwpBMgEur7gFAPPpq2Zh7H2D7eQcT",
                      "formats": [ { "uri": "ipfs://Qmb9QUXYn1PW8e7E2CwpBMgEur7gFAPPpq2Zh7H2D7eQcT", "mimeType": "video/mp4" } ] } } },
      { "balance": "1", "firstTime": "2026-10-21T16:00:00Z", "token": { "contract": { "address": "KT1RJ6PbjHpwc3M5rw5s2Nbmefwbuwbdxton" }, "tokenId": "44684", "standard": "fa2",
        "metadata": { "name": "NFT", "decimals": "0", "thumbnailUri": "ipfs://QmNrhZHUaEqxhyLfqoq1mtHSipkWHeT31LNHb1QEbDHgnc", "artifactUri": "ipfs://QmNNgpMfD227yefhGREQHHYAdB62hrTihUWJJnKuSHNxxx",
                      "formats": [ { "uri": "ipfs://QmNNgpMfD227yefhGREQHHYAdB62hrTihUWJJnKuSHNxxx", "mimeType": "video/mp4" } ] } } }
    ]
    """.data(using: .utf8)!

    @Test func picksNFTsAndBestImages() throws {
        let rows = try TzKTService.decode(Self.fixture)
        #expect(rows.count == 6)
        let nfts = TzKTService.nfts(from: rows)

        #expect(nfts.map(\.name) == ["United in Baking", "Captain Stake", "Clip", "NFT"])
        // A video with no still to show is still listed, with a placeholder tile.
        #expect(nfts[2].imageURLs.isEmpty && nfts[2].isMoving && !nfts[2].artifactURLs.isEmpty)
        #expect(nfts[0].date == ISO8601DateFormatter().date(from: "2026-10-21T16:48:10Z") && nfts[0].artifactMime == "image/jpeg" && !nfts[0].isMoving)
        #expect(nfts[1].date == nil && nfts[1].artifactMime == "image/png")
        // A video with only a marketplace's placeholder still is shown as that still, marked as a video.
        #expect(nfts[3].date == ISO8601DateFormatter().date(from: "2026-10-21T16:00:00Z") && nfts[3].isMoving && nfts[3].imageURLs.count == IPFS.gateways.count)
        #expect(nfts[0].id == "KT1RJ6PbjHpwc3M5rw5s2Nbmefwbuwbdxton:634799")
        // displayUri comes first, then thumbnailUri and the image artifact as fallbacks, one URL per gateway each.
        #expect(nfts[0].thumbnailURL?.absoluteString == "https://ipfs.filebase.io/ipfs/QmNrhZHUaEqxhyLfqoq1mtHSipkWHeT31LNHb1QEbDHgnc")
        #expect(nfts[0].imageURLs.count == 3 * IPFS.gateways.count)
        #expect(nfts[0].imageURLs.map { IPFS.gatewayContentPath(of: $0)?.cid } == (["QmNrhZHUaEqxhyLfqoq1mtHSipkWHeT31LNHb1QEbDHgnc", "QmXxvrULyrWH18e6kUinPNXt5PAwv6h7MPcmWbSw4DwDuP", "Qmaf8m2vtegsvoWybB2AL1wJ4Q79SwornWx8T7DbkYRhv9"].flatMap { Array(repeating: $0, count: IPFS.gateways.count) }))
        // An image artifact is acceptable when there is nothing else.
        #expect(nfts[1].thumbnailURL?.absoluteString == "https://ipfs.filebase.io/ipfs/QmSowixsFjPYXBbZecwPvgEw7TrV4bm6DN7nfJQmNS1ccv")
        #expect(nfts[1].balance == 20)
        // Fungible tokens, image-less tokens and video-only artifacts are not shown.
    }

    /// Both layers' NFTs intermingle newest first; undated ones follow in their own order.
    @Test func mergedNFTsAreNewestFirstAcrossLayers() {
        func nft(_ name: String, daysAgo: Int?) -> NFT {
            var nft = NFT(id: name, contract: "KT1x", tokenId: name, name: name, balance: 1, thumbnailURL: nil)
            nft.date = daysAgo.map { Date(timeIntervalSince1970: 1_790_000_000 - Double($0) * 86_400) }
            return nft
        }
        let layer1 = Portfolio(tokens: [], nfts: [nft("a", daysAgo: 1), nft("c", daysAgo: 10), nft("u1", daysAgo: nil)], state: .complete)
        let layer2 = Portfolio(tokens: [], nfts: [nft("b", daysAgo: 0), nft("d", daysAgo: 5), nft("u2", daysAgo: nil)], state: .complete).onLayer2()
        let merged = layer1.adding(layer2)
        #expect(merged.nfts.map(\.name) == ["b", "a", "d", "c", "u1", "u2"])
        #expect(merged.nfts.map(\.isLayer2) == [true, false, true, false, false, true])
        #expect(merged.state == .complete)
    }

    @Test(.tags(.network), .liveNetwork, .timeLimit(.minutes(1)))
    func captainStakeHasNFTsWithImages() async throws {
        let service = TzKTService(baseURL: Network.mainnet.tzktURL!)
        let nfts = try await service.nfts(for: Address("tz1dCaMnnMJk76UodjewCK67ABiXWjcKj73N"))
        #expect(nfts.count >= 1)
        #expect(nfts.allSatisfy { $0.thumbnailURL?.scheme == "https" })
        #expect(nfts.contains { $0.name == "Captain Stake" })
    }
}

struct ImageLoaderTests {
    @Test func downsamplesToRequestedSize() throws {
        // A 1000x500 red PNG made in memory.
        #if canImport(AppKit)
        let image = NSImage(size: NSSize(width: 1000, height: 500), flipped: false) { rect in
            NSColor.red.setFill(); rect.fill(); return true
        }
        let tiff = try #require(image.tiffRepresentation)
        let png = try #require(NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]))
        #else
        let png = try #require(solidPNG(width: 1000, height: 500, rgba: 0xFF0000FF))
        #endif

        let small = try #require(ImageLoader.downsample(png, maxPixelSize: 200))
        #expect(small.size.width == 200)
        #expect(small.size.height == 100)
        #expect(ImageLoader.downsample(Data("not an image".utf8), maxPixelSize: 200) == nil)
    }

    /// A display render over the size cap is over it on every gateway: the loader asks one
    /// gateway, skips the others for that content and goes on to the thumbnail.
    @Test func skipsEveryGatewayForContentTooLargeAndFallsBackToTheThumbnail() async throws {
        #if canImport(AppKit)
        let image = NSImage(size: NSSize(width: 40, height: 20), flipped: false) { rect in NSColor.blue.setFill(); rect.fill(); return true }
        let tiff = try #require(image.tiffRepresentation)
        let png = try #require(NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]))
        #else
        let png = try #require(solidPNG(width: 40, height: 20, rgba: 0x0000FFFF))
        #endif
        let large = "QmNrhZHUaEqxhyLfqoq1mtHSipkWHeT31LNHb1QEbDHgnc"
        let small = "QmXxvrULyrWH18e6kUinPNXt5PAwv6h7MPcmWbSw4DwDuP"
        let urls = IPFS.candidateURLs(for: "ipfs://\(large)") + IPFS.candidateURLs(for: "ipfs://\(small)")
        #expect(urls.count == 2 * IPFS.gateways.count)
        actor Log { var urls: [URL] = []; func add(_ url: URL) { urls.append(url) } }
        let log = Log()
        let loader = ImageLoader(fetch: { url in
            await log.add(url)
            if url.path.contains(large) { return .tooLarge }
            if url.host() == IPFS.gateways[0].host() { return .unavailable }
            return .data(png)
        })
        let loaded = await loader.image(for: urls, maxPixelSize: 100)
        #expect(loaded?.size.width == 40)
        // One request for the large content, then the thumbnail on the first gateway that serves it.
        let asked = await log.urls
        #expect(asked.count == 3)
        #expect(asked.filter { $0.path.contains(large) }.count == 1)
        #expect(asked.last?.host() == IPFS.gateways[1].host())
    }

    /// Collect United's display renders are 11 MB PNGs with 200 KB thumbnails (found on
    /// tz1gUCWWwmwEpc7eVd4NHy3UhL28K4j9L6jy): the tile must come from the thumbnail.
    @Test(.tags(.network), .liveNetwork, .timeLimit(.minutes(2)))
    func loadsATooLargeDisplayRenderByItsThumbnail() async {
        let urls = IPFS.candidateURLs(for: "ipfs://QmdK2YTx3mdAytcncXWt6gzYrXPtWcVFT9V3dUvZXj1kdf")
            + IPFS.candidateURLs(for: "ipfs://QmRHZdk1MY1sarQ5cDu45bZ5UM2x68AV3owh1YxWfajhdQ")
        let image = await ImageLoader().image(for: urls, maxPixelSize: 100)
        #expect(image != nil)
        #expect((image?.size.width ?? 0) <= 100)
    }

    @Test(.tags(.network), .liveNetwork, .timeLimit(.minutes(1)))
    func fallsThroughRateLimitedGatewaysToAWorkingOne() async {
        // A gateway that always 429s first, then one that works.
        let urls = [
            URL(string: "https://ipfs.io/ipfs/QmSowixsFjPYXBbZecwPvgEw7TrV4bm6DN7nfJQmNS1ccv")!,
            URL(string: "https://ipfs.filebase.io/ipfs/QmSowixsFjPYXBbZecwPvgEw7TrV4bm6DN7nfJQmNS1ccv")!,
        ]
        let image = await ImageLoader().image(for: urls, maxPixelSize: 100)
        #expect(image != nil)
        #expect((image?.size.width ?? 0) <= 100)
    }
}

#if !canImport(AppKit)
import CAdwaita

/// A PNG of one colour, made with gdk-pixbuf where AppKit is missing.
private func solidPNG(width: Int, height: Int, rgba: UInt32) -> Data? {
    guard let pixbuf = gdk_pixbuf_new(GDK_COLORSPACE_RGB, 1, 8, Int32(width), Int32(height)) else { return nil }
    defer { g_object_unref(UnsafeMutableRawPointer(pixbuf)) }
    gdk_pixbuf_fill(pixbuf, rgba)
    guard let texture = gdk_texture_new_for_pixbuf(pixbuf) else { return nil }
    return ArtworkCache.png(PlatformImage(texture: texture))
}
#endif
