# EVM dApps from a Tezos account (WalletConnect over NAC): design

*28 November 2026, after `EVMdappresearch.md`. Needs Etherlink 8.0; Previewnet runs it now.*

## The verdict

**Feasible for transactions; not for message signatures.**

The account a dApp sees is the Tezos account's EVM alias, and that alias has no private key.

- **Transactions work.** Every transaction can be carried out as a Michelson operation signed by the tz key, a NAC call through the gateway, in which the EVM call runs with `msg.sender` = the alias. Signet already does exactly this for Link and for withdrawals (`%call_evm` to `KT18oDJJ…`).
- **Message signatures don't.** A signature-based login (Sign-In with Ethereum), a `personal_sign` or an EIP-712 signature such as a permit or an off-chain order cannot be checked against the alias:
  - The rescue account spec (tz-alias-recovery `SPEC.md` §5) says outright: "There is no ERC-1271".
  - On Etherlink itself the clone is never deployed at all: its init code reverts when the GUARD address has code, which the Tezos X kernel gives it.

So Signet can be a "send transactions" wallet for EVM dApps, as smart-account wallets are, and must refuse signing requests clearly.

## What works and what doesn't

| dApp asks for | Signet does |
|---|---|
| connect (`eth_accounts`, `eth_requestAccounts`, `eth_chainId`) | the alias, on Etherlink's EVM chain id (42793 mainnet, 127823 Shadownet, Previewnet's own) |
| `eth_sendTransaction {to, data, value, gas?}` | `buildMichelsonToEvmCall` → `toTransferParams` (octez.js utils, already bundled) → the approved-limits path (estimate, show, sign with any key kind Signet signs with: clear, encrypted, Ledger, AirGap, remote) → inject on the Layer 2 Michelson node → answer `getEthereumTransactionHash(opHash)`, the synthetic EVM transaction the dApp then polls for a receipt |
| `wallet_switchEthereumChain` | only between Etherlink networks Signet has Layer 2 on for; else error 4902 |
| `personal_sign`, `eth_sign`, `eth_signTypedData*` | refused (EIP-1193 error 4200, "unsupported method") with an explanation in the sheet; a dApp that requires a sign-in will not work |
| `eth_signTransaction`, `eth_sendRawTransaction` | refused: there is no EVM key |
| reads (`eth_call`, `eth_getBalance`, …) | not ours: dApps read through their own RPC |

**Consequences for dApps:**
- Plain DeFi (swap, lend, approve then call, NFT mints) should work.
- Anything that logs in by signature does not: Snapshot, marketplaces that sign listings, dApps whose sessions start with SIWE.
- Permit (EIP-2612) fails. Good dApps fall back to `approve`.

## WalletConnect in Signet

Use Reown's native Swift SDK, `reown-com/reown-swift` (`ReownWalletKit`, 2.4.1 of 26 November 2026, macOS 11+), as an SPM package beside Sparkle. Don't bundle the JS WalletKit into the bridge: it would need a WebSocket polyfill for JavaScriptCore, and the native SDK does relay, crypto and session storage itself.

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

## Plan, on branch `claude@evm-dapps`

1. **Spike (bridge only):** `evmCallParams` / `estimateEvmCall` / `sendEvmCall` in `src/bridge.js` on the approved-limits path, plus a live Previewnet test that does approve then transferFrom on a test ERC-20 and checks the receipt via the EVM RPC. This answers unknowns 1–5 and gives "Send to an EVM contract" even without WalletConnect.
2. **Reown WalletKit:** pairing, session proposal and request queue, behind a protocol with a mock for tests.
3. **Sheets:** "EVM dApps…" (pair and sessions), the request sheet, Scan QR and `wc:` links.
4. **Mainnet:** after Horus is live and the spike has been repeated on mainnet with small amounts.

## Worth asking Trilitech

The one change that would make sign-in work: if the alias account on Etherlink (the kernel's forwarder) implemented ERC-1271 `isValidSignature`, verifying a Tezos signature with the same rules as `execute` (§3/§4 of the rescue spec), then `personal_sign` and EIP-712 could be answered with a tz signature, and SIWE-style logins would work for every Tezos wallet. The same would hold for the rescue account on other chains. Not in v1, which is frozen.
