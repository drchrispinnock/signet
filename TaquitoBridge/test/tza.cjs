// Offline regression for tza accounts (protocol Vienna). The vector is the tza account created on
// Viennanet (vienna-tza.json: its init_account as applied, its keyring and authenticator hash, and
// the node's forging), so the address, the keyring and both proofs are the chain's.
const assert = require('node:assert/strict');
const fs = require('node:fs');
const vm = require('node:vm');
const path = require('node:path');
const crypto = require('node:crypto');
const { build } = require('esbuild');

async function load(file, extra = '') {
  const source = fs.readFileSync(path.resolve(__dirname, '../src', file), 'utf8') + extra;
  const result = await build({ stdin: { contents: source, resolveDir: path.resolve(__dirname, '../src'), sourcefile: file }, bundle: true, write: false, format: 'iife', globalName: 'API', platform: 'browser', target: 'safari17' });
  const context = { console: { log() {}, warn() {}, error() {} }, Buffer, URL, Headers, Request, Response, TextEncoder, TextDecoder, crypto: crypto.webcrypto, setTimeout, clearTimeout,
    fetch: async () => { throw new Error('network prohibited'); }, __signet: {} };
  vm.createContext(context); vm.runInContext(result.outputFiles[0].text, context); return context.API;
}

const v = JSON.parse(fs.readFileSync(path.resolve(__dirname, 'vienna-tza.json'), 'utf8'));
const plain = (x) => JSON.parse(JSON.stringify(x));

(async () => {
  const t = await load('tza.js', `
export { b58Encode, PrefixV2, computeAuthenticatorHash } from "@tezos-x/octez.js-utils";
export { localForger } from "@tezos-x/octez.js-local-forging";
`);
  const [init] = v.init.contents;
  const { chainId } = v.provenance;
  const prefixes = [t.PrefixV2.Ed25519Signature, t.PrefixV2.SLHDSASignature];
  const keys = v.keyring.map(({ name, public_key }, i) => ({ name, publicKey: public_key, proof: t.b58Encode(init.initial_keyring[i].args[1].args[1].bytes, prefixes[i]) }));
  const bare = keys.map(({ name, publicKey }) => ({ name, publicKey }));

  // The address and the hash are the chain's.
  assert.equal(t.tzaAddress(JSON.stringify(bare), init.salt), v.account);
  assert.equal(t.computeAuthenticatorHash(bare), v.authenticatorHash);

  // The init_account built from the keys forges to the bytes the node forged.
  const params = t.initTzaParams(v.account, JSON.stringify(keys), init.salt, chainId);
  assert.equal(params.length, 1);
  assert.equal(params[0].kind, 'init_account');
  assert.equal(params[0].source, v.account);
  assert.equal(await t.localForger.forge({ branch: v.init.branch, contents: v.init.contents }), v.unsignedHex);

  // Refused: another salt, a keyring without the rescue key, a proof for another chain or
  // account, a proof missing, a malformed salt.
  assert.throws(() => t.initTzaParams(v.account, JSON.stringify(keys), '00', chainId), /do not make that tza address/);
  assert.throws(() => t.initTzaParams(t.tzaAddress(JSON.stringify(bare.slice(0, 1)), init.salt), JSON.stringify(keys.slice(0, 1)), init.salt, chainId), /rescue_key/);
  assert.throws(() => t.initTzaParams(v.account, JSON.stringify(keys), init.salt, 'NetXdQprcVkpaWU'), /not its proof/);
  assert.throws(() => t.initTzaParams(v.account, JSON.stringify([keys[0], bare[1]]), init.salt, chainId), /proof of possession/);
  assert.throws(() => t.tzaAddress(JSON.stringify(bare), 'XY'), /Not a salt/);
  assert.throws(() => t.tzaAddress(JSON.stringify(bare), '00'.repeat(33)), /Not a salt/);
  // The named-key signature the chain applied names `default` and carries the keyring's hash.
  assert.deepEqual(plain({ key_name: v.init.signature.key_name, hash: v.init.signature.authenticator_hash }), { key_name: 'default', hash: v.authenticatorHash });

  console.log('PASS tza accounts: address, keyring, proofs and init_account as Viennanet');
})().catch((error) => { console.error(error); process.exit(1); });
