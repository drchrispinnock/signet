// A WalletConnect v2 wallet for Tezos accounts acting as their Etherlink EVM alias.
// MIT licensed, like the rest of Signet; no imports from Signet and no Reown SDK code, so it
// can live on its own (or in octez.js) once proven. Hosts provide a WebSocket, storage and UI.
export * from "./protocol.js";
export * from "./evm.js";
export { RelayClient, RelayError } from "./relay.js";
export { WalletConnectWallet, LIMITS } from "./wallet.js";
