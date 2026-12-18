# Vendored octez.js

Signet bundles a build of octez.js that understands protocol Vienna's stateful accounts. It is
Arthur Breitman's `murbard@stateful-accounts` branch of https://github.com/trilitech/octez.js
(commit `c9ba41a2c`) with the patches in `patches/` applied:

- `0001`: see stateful accounts on real nodes (the read adapter dropped their constants).
- `0002`: Vienna's formats: SLH-DSA-SHA2-128s keys and signatures (`SLpk`, `SLsk`, `SLesk`,
  `SLsig`), the whole-value checksum of multipart Base58, SLH-DSA signing and verification, the
  SLH-DSA rescue key and Vienna's upgrade parameter, the 32-byte authenticator hash, and
  detection by the upgrader's address.
- `0003`: Vienna's named-key (`For_auth`) signatures (a case byte, a 32-byte hash, always
  present) and keyring entries with a proof of possession for every key, checked against
  operations Viennanet applied.
- `0004`: Vienna's `init_account`: `initial_keyring` with every key's proof for the tza address
  (a `default` and an SLH-DSA `rescue_key`), no `bls_proofs` or `set_rescue_key`, and the
  creation batch signed by name with the hash of that keyring, checked against a tza account
  created on Viennanet.
- `0005`: Vienna's tz7, BLS48-581 (in place of Alpha's FAEST, which shared its key hash prefix):
  `tz7`/`B8pk`/`B8sk`/`B8esk`/`B8sig`, signing and proofs of possession in TypeScript (no
  verification: that needs the pairing, so the node checks tz7 signatures), and local forging
  of a proof of any scheme in key updates, checked against Viennanet's forging.

To rebuild the tarballs:

```sh
git clone https://github.com/trilitech/octez.js && cd octez.js
git checkout c9ba41a2c && git am <signet>/TaquitoBridge/vendor/octez.js/patches/*.patch
npm ci --ignore-scripts
npx nx run-many --target=build --projects=@tezos-x/octez.js-core,@tezos-x/octez.js-utils,@tezos-x/octez.js-rpc,@tezos-x/octez.js-michel-codec,@tezos-x/octez.js-michelson-encoder,@tezos-x/octez.js-local-forging,@tezos-x/octez.js-signer,@tezos-x/octez.js-http-utils,@tezos-x/octez.js,@tezos-x/octez.js-ledger-signer
for p in core utils rpc michel-codec michelson-encoder local-forging signer http-utils "" ledger-signer; do
  (cd packages/octez.js${p:+-$p} && npm pack --pack-destination <signet>/TaquitoBridge/vendor/octez.js)
done
cd <signet>/TaquitoBridge && npm install && npm run build
```

`npm install` records each tarball's integrity in `package-lock.json`; check it changed when a
tarball did. Move back to a published release once octez.js ships Vienna's stateful accounts.
