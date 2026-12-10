# Signing for a Tezos account's EVM alias on Etherlink 8.0 — research notes

*Prepared 28 November 2026. Etherlink 8.0 ("Horus") is a governance proposal, not yet confirmed live on Mainnet; a release candidate runs on the Tezos X Previewnet.*

## Question

We hold a tz1/tz2/tz3 key that has an EVM alias (0x…) on Etherlink. Can we sign for that alias, so we can build a WalletConnect facility and use EVM dApps from Signet (and other wallets)?

## Short answer

Not as a normal EVM account. Nobody can sign a raw Ethereum transaction or an `ecrecover`-style signature for the alias, because it has no private key.

The tz key *can* make the alias act on Etherlink through Native Atomic Composability (NAC). A Tezos operation calls the NAC gateway, and the EVM call runs with `msg.sender` = alias. So a WalletConnect bridge is feasible if Signet translates EVM requests into NAC calls rather than trying to sign EVM transactions directly.

## What changes in Etherlink 8.0

**Before (7.0).** The alias was `keccak256(utf8(tz_address_base58check))[0:20]`. It was meaningful only on Etherlink, and nobody could sign for it anywhere. Funds sent to it on other EVM chains were lost.

**After (8.0, RFC-26051).** For tz1, tz2 and tz3:

- The alias is the CREATE2 address of a "rescue-account" smart-wallet clone.
- It is deployed through the Safe singleton factory `0x914d7Fec6aaC8cd542e72Bca78B30650d45643d7`, which has the same address on every Safe-supported chain.
- There is one implementation per key type (tz1, tz2, tz3), and the clone embeds the account's public key hash.
- The contract can be deployed on other EVM chains and is controlled by the Tezos key, so mis-sent funds can be recovered.

Other details:

- tz4, tz5 and KT1 keep the old hash-based alias.
- There is no migration. Old aliases keep forwarding tez but stop being the account's alias.
- Aliases can be materialized on demand on both interfaces, without first making a NAC call.
- Use the latest octez.js: `getEthereumAlias` implements the new derivation.
- EVM node 0.68 is required.

**Implication.** The alias is a contract address, not an EOA. Even for tz2 (secp256k1), the "normal" Ethereum address of that public key is different from the alias.

## Proposed WalletConnect design (transactions)

1. Report `getEthereumAlias(tz…)` as the session's EVM account.
2. On `eth_sendTransaction`, take `{to, data, value}` and wrap it with `buildMichelsonToEvmCall`, then `toTransferParams` (in `@tezos-x/octez.js-utils`).
3. Sign with the tz key (Ledger supported) and inject on Etherlink's Michelson interface.
4. Return the EVM tx hash via `getEthereumTransactionHash`, so the dApp's `eth_getTransactionReceipt` polling works.

This is the same model smart-account wallets use.

**Things to test:**

- Gas estimation and fee display: fees are paid by the Michelson operation, not as EVM gas from the alias.
- `tx.origin` may not equal the alias, which affects some dApps.
- `value` transfers through the gateway.
- Whether the alias must be materialized before first use.
- How to handle unsupported methods (`eth_signTransaction`, `eth_sendRawTransaction`): reject them clearly.

## Open issue: message signing

*Answered 10 December 2026: on Etherlink the alias's `AliasForwarder` does implement ERC-1271 with Tezos signature checks. See "The verdict" in `EVMdapps.md`.*

dApps also use `personal_sign` and `eth_signTypedData_v4`, for example for Sign-In with Ethereum, permits and off-chain orders.

- For contract accounts, these signatures verify only via **ERC-1271** `isValidSignature`. Before the account is deployed, the dApp must also support **ERC-6492**.
- **To check in `trilitech/tz-alias-recovery` (SPEC.md, artifacts/frozen.json):**
  - Does the rescue account implement ERC-1271 with Tezos signature checks (Ed25519 for tz1, secp256k1 for tz2, P-256 for tz3)?
  - Does it expose a general execute or call entrypoint, or only recovery/sweep functions?
  - What is its code and behaviour on Etherlink itself, compared with on other chains?
- Without ERC-1271, transactions work, but signature-based logins and permits fail.
- The "rescue" framing suggests that off Etherlink the contract may only support recovery, not general dApp use.

## Next steps

1. Read SPEC.md for an ERC-1271 path and an execute entrypoint. These decide between a full WalletConnect wallet and a send-transactions-only wallet.
2. Prototype the NAC-backed `eth_sendTransaction` flow on Tezos X Previewnet with the latest octez.js.
3. Re-enable Signet's Etherlink receive address once the new derivation is supported. It was removed because the old address would stop being the user's after the upgrade.

## Sources

- Etherlink 8.0 "Horus" proposal summary — https://egamers.io/etherlink-8-0-horus-proposal-targets-recoverable-evm-aliases-and-michelson-fixes/
- octez.js releases (NAC helpers, `getEthereumAlias`) — https://github.com/trilitech/octez.js/releases
- octez.js PR #152, RFC-26051 alias derivation — https://github.com/trilitech/octez.js/pull/152
- Etherlink docs PR #471, recoverable EVM aliases — https://github.com/etherlinkcom/docs/pull/471
- Etherlink docs, accounts and aliases (pre-8.0) — https://docs.etherlink.com/overview/accounts-and-aliases
- Etherlink docs, RPC reference (alias RPCs) — https://docs.etherlink.com/michelson/developing/rpc-reference
- Signet for Windows releases — https://github.com/drchrispinnock/signet-windows/releases
