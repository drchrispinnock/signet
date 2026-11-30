{id: ID250-whatscoming_1_What}
# What's Coming in Signet

Signet is still under development and I will continue to add features for the foreseeable future. Here are some possible directions.

**User interface enhancements and changes**

The user interface is too wordy and isn't necessarily the best. Over time I will refine it to give the user the best experience.

**Sapling support**

Sapling support offers anonymous transactions and has been a feature on Tezos for a long time. I intend to add Sapling support to Signet very soon.

**Better Etherlink/Tezos X support**

At the moment, we support `tz1,2,3` addresses on the layer 2. These can be mapped to an EVM alias and Signet already supports this. At some point in the future it will be possible to use this address with EVM dApps and smart contracts. We also need to be able to connect to dApps using EVM addresses, which means adding WalletConnect support and solving some other problems too. Generally, EVM accounts need to be treated as first-class citizens.

**Swapping and obtaining other tokens**

Other wallets support swapping tokens at DEXes in the wallet. We might investigate this in a later release, but you can go to a DEX and connect it as a dApp, as we saw earlier.

**Post-quantum support**

Once Taquito supports `tz6` addresses, I will add support for them. They will likely only be used for consensus, but for completeness we will need to use them on the chains.

**TzEL shielded transactions**

TzEL is a smart rollup for private post-quantum transactions. You can move your tez into the rollup (called "shielding" them), then transfer them to other accounts. You can withdraw them (that is "unshield" them) from the rollup. TzEL is available on *Shadownet* and it will soon be available on *Quantumnet*. Signet is able to use the TzEL rollup on *Shadownet* today but it is an early implementation. You can enable `Shielded Transactions` in the menu.

**Mobile support**

Signet Go is under development and is a port to the iPhone and iPad. There are considerations to get the applications into the app stores. The iOS version will not have `Buy`. It will not have TzEL shielded transactions.
