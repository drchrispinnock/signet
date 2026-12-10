# EVM dApps from a Tezos account (WalletConnect over NAC): design

*28 November 2026, after `EVMdappresearch.md`. Needs Etherlink 8.0; Previewnet runs it now.*

## The verdict

**Feasible, for transactions and (on Etherlink) for message signatures.**

The account a dApp sees is the Tezos account's EVM alias, and that alias has no private key.

- **Transactions work.** Every transaction can be carried out as a Michelson operation signed by the tz key, a NAC call through the gateway, in which the EVM call runs with `msg.sender` = the alias. Signet already does this for Link, withdrawals and Send to a 0x address.
- **Message signatures work where the verifier uses ERC-1271.** *(Corrected 10 December 2026; this note first said they could not work.)* On Etherlink a materialized alias is an EIP-7702 delegation to the kernel's `AliasForwarder` (`0xff…ffff08`), whose `isValidSignature(hash, sig)` checks a plain Tezos signature against the tz1/tz2/tz3 key stored at materialization, through the `verifyTezosSignature` precompile (`0xff…0a`). The rescue account spec's "There is no ERC-1271" is about the rescue clones on other chains, not Etherlink. Source: Antony L (author of tezos-x-wallet), and Alex Skene's `github.com/trilitech/privy-1271-test-dapp` (`TEZOS-X-ALIASES.md`), verified on Etherlink mainnet with viem, thirdweb and Privy:
  - The bytes signed are **`blake2b_256(hash)`**, i.e. the tz key RAW-signs the 32-byte EIP-191 (`personal_sign`) or EIP-712 digest with no watermark, exactly as Taquito's `signer.sign(hex)` does. The signature is the raw 64 bytes (edsig/spsig1/p2sig decoded), not 65-byte `r‖s‖v`.
  - **Before materialization**, wrap it in ERC-6492 with the runtime gateway precompile as the "factory": `abi.encode(0xff00…0007, materializeAlias("tezos", tz, publicKey), sig) ‖ 0x6492…6492`. `materializeAlias` is permissionless and works under `eth_call`, so verifiers that support 6492 accept it without anything on chain.
  - **Limits we cannot fix:** a verifier that only does `ecrecover` (many self-hosted SIWE checks) always fails; Privy checks ERC-1271 only on chains it has enabled (Etherlink mainnet since November 2026); thirdweb's in-app SDK hard-codes chain 1 for SIWE.
  - **Which keys can sign:** clear, encrypted and remote keys can sign 32 raw bytes. The Ledger Tezos app is unlikely to sign raw bytes, and AirGap signs operations only. Signing exactly 32 bytes we hashed ourselves can never be an operation, block or consensus signature (those are longer and watermarked), so this does not weaken S03's rule for Tezos `sign_payload`.

## What works and what doesn't

| dApp asks for | Signet does |
|---|---|
| connect (`eth_accounts`, `eth_requestAccounts`, `eth_chainId`) | the alias, on Etherlink's EVM chain id (42793 mainnet, 127823 Shadownet, Previewnet's own) |
| `eth_sendTransaction {to, data, value, gas?}` | the gateway's generic `%call` with the calldata as body (see the spike: any selector works; octez.js's `buildMichelsonToEvmCall` only knows a handful of signatures) → the approved-limits path (estimate, show, sign with any key kind Signet signs with: clear, encrypted, Ledger, AirGap, remote) → inject on the Layer 2 Michelson node → answer `getEthereumTransactionHash(opHash)`, the synthetic EVM transaction the dApp then polls for a receipt |
| `wallet_switchEthereumChain` | only between Etherlink networks Signet has Layer 2 on for; else error 4902 |
| `personal_sign`, `eth_signTypedData_v4` | Signet hashes the message itself (EIP-191 / EIP-712), shows it, RAW-signs the 32-byte digest with the tz key and answers the 64-byte signature, ERC-6492-wrapped while the alias has no code. Works with verifiers that fall back to ERC-1271 |
| `eth_sign` (signs an arbitrary hash) | refused (4200): the user cannot see what they sign |
| `eth_signTransaction`, `eth_sendRawTransaction` | refused: there is no EVM key |
| reads (`eth_call`, `eth_getBalance`, …) | not ours: dApps read through their own RPC |

**Consequences for dApps:**
- Plain DeFi (swap, lend, approve then call, NFT mints) should work.
- Anything that logs in by signature does not: Snapshot, marketplaces that sign listings, dApps whose sessions start with SIWE.
- Permit (EIP-2612) fails. Good dApps fall back to `approve`.

## WalletConnect in Signet

**Decided 10 December 2026: Signet's own implementation, as a JavaScript library in the bridge** (`TaquitoBridge/src/walletconnect/`). Reown's SDKs (Swift `reown-swift`, JS WalletKit) are under the "WalletConnect Community License" since August 2025 (a 500 monthly-active-user cap, Reown owning modifications, its licence and branding shipped), which does not suit an MIT wallet. The library is written from the protocol with `@noble/*` crypto, imports nothing from Signet, and is shared by the macOS, Windows and GTK apps, which all embed `taquito-bridge.js`; each host supplies only a WebSocket (`__signet.websocketOpen/Send/Close`), storage for its state and the sheets. It can later live in its own repository or beside `octez.js-wallet-connect` as its wallet-side companion. What follows was the original plan; the shape (pairing, sheets, sessions per directory) still holds, Reown's Verify does not (that is their service).

- **Project ID:** it needs a Reown project id (free, from cloud.reown.com, under Chris's account). It is public by design and goes in `Info.plist`. This is the one decision that is Chris's: Reown's terms, and Signet's name and icon in the wallet metadata.
- **Pairing:**
  - A dApp shows a `wc:` URI as a QR code. Scan QR code already reads codes, so `QRPayload.classify` gains `.walletConnect`. Paste goes in a new "EVM dApps…" sheet, and `wc:` links register as a URL scheme like `signet://`.
  - The proposal sheet shows the dApp's metadata, and Reown's Verify result (domain checked, unknown, or flagged as a threat), loudly.
  - The user picks the account (tz1–tz3, Layer 2 on), and Signet approves the `eip155:<chain>` namespace with the alias and the methods above.
- **Requests:** queued like Octez Connect requests (S19 budgets). An `eth_sendTransaction` sheet shows:
  - the decoded call (reuse the rescue spec's rendering rules for transfer, approve, setApprovalForAll and the rest, else "unknown call" with the selector);
  - the value in tez (1 mutez = 10¹² wei; a value that is not a whole number of mutez is refused, which is what `weiToMutezExact` throws);
  - the fee, paid by the tz account on Layer 2, not as EVM gas.
- **Sessions:** kept per wallet directory like `octez-connect.json`. Disconnect is in the same sheet.
- **Shape:** the Octez Connect manager (`DAppConnectionManager`), and its identity and grant rules (S04/S08), are the model. Every request's account must be one the session granted.

## Unknowns to test on Previewnet before building the UI

1. **Receipts:** does the EVM node serve a receipt for `getEthereumTransactionHash(op)` with the right `from` (the alias), logs and status? dApps wait on it.
2. **`tx.origin`:** what is it inside a NAC call? Contracts that check `tx.origin == msg.sender` would refuse.
3. **Gas:** is the dApp's `gas` usable? Check `NAC_RECOMMENDED_GAS` (about 2.4–2.6M) against `eth_estimateGas` from the alias, and what a revert inside the EVM call does to the Michelson operation (fails as a whole, one hopes).
4. **Values:** does a `value` pass with the call (it does for the withdrawal precompile)?
5. **Alias state:** must the alias be materialized or linked first? Signet's Link flow already handles that.
6. **Batches:** EIP-5792 `wallet_sendCalls` could map onto one Michelson group. Later.

## Spike results (Previewnet, 28 November 2026)

**Setup:**
- A fresh tz1, `tz1TcZyM…`, funded from the Shadownet faucet and deposited to Previewnet. Its alias is `0xaf8b…7dff`.
- A throwaway EVM key, funded by experiment A, which deployed two hand-assembled contracts:
  - a logger (`0xa52e…081a`), which logs `msg.sender`, `tx.origin`, `msg.value` and the calldata for any call;
  - a reverter (`0xba71…0ac8`), which always reverts.
- Driven from Node with octez.js 25.1.0-rc.2 and viem, against the Layer 2 Michelson node and `evm.previewnet.tezosx.nomadic-labs.com` (chain id 128064).

| # | What | Result |
|---|---|---|
| A | `%call` with no calldata (octez.js's bare transfer) of 3 tez to the EOA | Arrived. `eth_getTransactionReceipt(getEthereumTransactionHash(op))` answers status 1, `from` = alias. The synthetic transaction itself shows `to` = alias, `value` 0, `input` 0x, gas price 0. Don't rely on its fields; the receipt and logs are right. |
| B | `%call_evm` `setNumber(uint256)` with 1 tez | Logger saw `msg.sender` = alias, **`tx.origin` = alias**, value 10¹⁸ wei, the exact calldata. Fee about 1,300 mutez, no storage. Receipt status 1. |
| C | **Generic `%call` with the raw calldata as the HTTP body** (`POST http://ethereum/<to>`) | **Logger saw the calldata byte for byte** (`0xdeadbeef…`, a selector nobody knows). Fee about the same as B. |
| D | `%call_evm` to the reverter | Simulation fails (`tezosx_internal.transfer.gateway_error`), so it is refused at estimate time and nothing is signed or injected. |
| E | The alias on the EVM side | Code `0xef0100ff…ffff08`: an EIP-7702 delegation to the kernel's forwarder. Nonce 0, **balance 0** while the tz1 holds 21 tez on Layer 2. `eth_estimateGas` from the alias works without a value (641,092 gas for the logger). With a value it fails "lack of funds", because the alias holds nothing on the EVM side. |

**What this changes:**
1. **Any calldata can be sent**, so the signature problem is gone. octez.js maps a selector to a signature only from its short known list, but the generic `%call` entrypoint takes raw calldata. Signet should build `%call` itself:
   - url `http://ethereum/<to>`, method 1 (POST), no headers, body = calldata, value in mutez;
   - `weiToMutezExact`, so a value finer than a mutez is refused.
   It should not use `buildMichelsonToEvmCall` for calls with calldata.
2. **`tx.origin == msg.sender`** inside a NAC call, so contracts that insist on EOA callers accept it.
3. **Reverts are caught before signing**, as Signet's approved-limits path wants.
4. **dApps see a native balance of 0** (finding E):
   - the account's tez live on the Michelson side and the forwarder passes anything sent to the alias straight on;
   - a dApp that checks the XTZ balance before enabling a button, or estimates gas with a value, will balk;
   - ERC-20s and NFTs are held by the alias, so token balances are right.
   Chris was told (9 December 2026) this is not a problem in practice.
5. Receipts work, so dApps that wait for confirmation will see it.

## Plan

1. **Bridge calls — done (28 November 2026):** `evmCallParams` / `estimateEvmCall` / `sendEvmCall` in `src/bridge.js` on the approved-limits path (raw-calldata `%call`), offline tests of the parameter, and a live Previewnet test.
2. **Send to a 0x address — done (9 December 2026), merged into main.**
3. **WalletConnect — built (10 December 2026, branch `claude@walletconnect`):** the bridge library (pairing, proposals, sessions, request queue, EIP-191/EIP-712, ERC-6492), its offline tests, and the macOS host (socket hook limited to the relay, private state file, its own bridge instance). Waits for a Reown project id for the first live test.
4. **Sheets — built:** pairing and sessions (since December 2026 in the one dApps sheet, which tells `wc:` codes from Octez Connect ones), the proposal and request sheets, Scan QR and `wc:` links.
5. **Message signing — built** as above; the privy-1271 test dApp is the first live check.
6. **Listing:** a "Wallet" project in the WalletConnect dashboard, submitted as a Desktop Wallet for WalletGuide. It only adds an "open the app" button, and RainbowKit, ConnectKit and Privy show short lists of their own, so pasting or scanning the generic `wc:` URI stays the path that works everywhere (Antony L).

## octez.js

Antony L suggests octez.js's `buildMichelsonToEvmCall`, `toTransferParams` and `getEthereumTransactionHash` rather than the relayer. Signet keeps the raw-calldata `%call` for dApp calls, since `buildMichelsonToEvmCall` needs each method's signature; that builder, and the 1271 signature wrapping, are the parts worth offering to `octez.js-tezosx`.
