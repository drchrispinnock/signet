# Vendored Octez Connect

Signet bundles Octez Connect from Chris Pinnock's branch `feat/tza-stateful-accounts`
(https://github.com/drchrispinnock/octez.connect, commit `a50b9487e`), which is
trilitech/octez.connect#108: wallets can share protocol Vienna's `tza` (stateful) accounts as
`walletType: "stateful_account"`. Octez Connect 5.0.5's own check of a permission response, run by
the wallet SDK before the response is sent, refuses any `tza` address. The branch is master at
5.0.6 (the 5.0.6 release candidate and the fixes after it) plus that change.

To rebuild the tarballs:

```sh
git clone https://github.com/drchrispinnock/octez.connect && cd octez.connect
git checkout a50b9487e5c192edc719b8dbc0cf40a515584c9f
npm ci --ignore-scripts && npm run build:packages
for p in blockchain-tezos core transport-matrix transport-postmessage types utils wallet; do
  (cd packages/octez.connect-$p && npm pack --pack-destination <signet>/TaquitoBridge/vendor/octez.connect)
done
cd <signet>/TaquitoBridge && npm install && npm run build
```

Move back to a published release once #108 is merged and released.
