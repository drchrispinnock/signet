@testable import Signet

extension WalletViewModel {
    /// Layer 2 is on by default for Mainnet and Shadownet (0.9.23); tests about layer 1 alone,
    /// or about what turning Layer 2 on changes, start from it off.
    @discardableResult
    func layer2Off() -> WalletViewModel {
        setL2Enabled(false, for: .mainnet)
        setL2Enabled(false, for: .shadownet)
        return self
    }
}
