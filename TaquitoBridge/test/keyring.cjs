// Offline regression for keyring changes of a stateful account (protocol Vienna). The vector is
// an %add_key Viennanet applied (vienna-keyring.json), so the parameter and the key's proof are
// the chain's. Then fresh keys of every scheme a keyring takes make and check their proofs.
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

const v = JSON.parse(fs.readFileSync(path.resolve(__dirname, 'vienna-keyring.json'), 'utf8'));

(async () => {
  const k = await load('keyring.js', `
export { InMemorySigner } from "@tezos-x/octez.js-signer";
export { proveOver } from "./consensuskey.js";
export { generateKeyPair } from "./index.js";
export { signerFor } from "./signers.js";
export { signForged } from "./operations.js";
export { b58Encode, PrefixV2 } from "@tezos-x/octez.js-utils";
`);
  // tz1 and tz3 keys are made in Swift; here from random seeds.
  const makeKey = async (scheme) => {
    if (scheme === 'tz1' || scheme === 'tz3') {
      const secretKey = k.b58Encode(crypto.randomBytes(32), scheme === 'tz1' ? k.PrefixV2.Ed25519Seed : k.PrefixV2.P256SecretKey);
      const signer = new k.InMemorySigner(secretKey);
      return { secretKey, publicKey: await signer.publicKey(), address: await signer.publicKeyHash() };
    }
    return k.generateKeyPair(scheme);
  };

  // The applied %add_key, rebuilt from its name, key and proof.
  const [name, [publicKey, proof]] = [v.parameters.value.args[0].string, v.parameters.value.args[1].args.map((a) => a.string)];
  const params = k.namedCallParams(v.account, { kind: 'add', name, publicKey, proof });
  assert.equal(params.to, v.account);
  assert.equal(params.amount, 0);
  assert.deepEqual(JSON.parse(JSON.stringify(params.parameter)), v.parameters);

  // The chain's proof checks for that account and chain, and for no other.
  assert.equal(k.checkKeyringProof(v.chainId, v.account, publicKey, proof), true);
  assert.equal(k.checkKeyringProof(v.chainId, 'tz1burnburnburnburnburnburnburjAYjjX', publicKey, proof), false);
  assert.equal(k.checkKeyringProof('NetXdQprcVkpaWU', v.account, publicKey, proof), false);

  // A removal, a replacement, a transfer; and what is refused before anything is signed.
  assert.deepEqual(JSON.parse(JSON.stringify(k.namedCallParams(v.account, { kind: 'remove', name: 'second' }).parameter)), { entrypoint: 'remove_key', value: { string: 'second' } });
  const set = k.namedCallParams(v.account, { kind: 'set', keys: [{ name: 'default', publicKey, proof }] }).parameter;
  assert.equal(set.entrypoint, 'set_keys');
  assert.equal(set.value.length, 1);
  assert.deepEqual(JSON.parse(JSON.stringify(k.namedCallParams(v.account, JSON.stringify({ kind: 'transfer', to: v.account, amountMutez: '5' })))), { to: v.account, amount: 5, mutez: true });
  assert.throws(() => k.namedCallParams(v.account, { kind: 'add', name, publicKey }), /without its proof/);
  assert.throws(() => k.namedCallParams(v.account, { kind: 'add', name: 'bad name', publicKey, proof }));
  assert.throws(() => k.namedCallParams(v.account, { kind: 'remove', name: '' }));
  assert.throws(() => k.namedCallParams(v.account, { kind: 'transfer', to: v.account, amountMutez: '0' }), /amount/);
  assert.throws(() => k.namedCallParams(v.account, { kind: 'transfer', to: 'tz1nope', amountMutez: '1' }), /address/);
  assert.throws(() => k.namedCallParams(v.account, { kind: 'mint' }), /keyring change/);

  // Every scheme a keyring takes makes its proof: a plain signature of the message, or a BLS
  // proof of possession over it; each checks for its account only.
  for (const scheme of ['tz1', 'tz2', 'tz3', 'tz4', 'tz5', 'slhdsa']) {
    const pair = await makeKey(scheme);
    const signer = new k.InMemorySigner(pair.secretKey);
    const message = k.keyringProofMessage(v.chainId, v.account, pair.publicKey);
    const made = await k.proveOver(signer, message);
    assert.equal(k.checkKeyringProof(v.chainId, v.account, pair.publicKey, made), true, scheme);
    assert.equal(k.checkKeyringProof(v.chainId, 'tz1burnburnburnburnburnburnburjAYjjX', pair.publicKey, made), false, scheme);
  }

  // A keyring key signs as its account inside a StatefulAccountSigner; only a key Signet holds.
  const pair = await makeKey('tz1');
  const keySpec = { kind: 'secret', secretKey: pair.secretKey, address: pair.address };
  const stateful = await k.signerFor({ ...keySpec, account: v.account, keyName: 'second' });
  assert.equal(await stateful.publicKeyHash(), v.account);
  assert.equal(await stateful.publicKey(), pair.publicKey);
  await assert.rejects(k.signerFor({ kind: 'ledger', path: "44'/1729'/0'/0'", derivationType: 0, address: v.account, account: v.account, keyName: 'x' }), /held in the wallet/);
  await assert.rejects(k.signerFor({ ...keySpec, account: v.account }), /account and name/);
  await assert.rejects(k.keyringProof('http://unused.invalid', { kind: 'ledger' }, v.account), /holds itself/);
  await assert.rejects(k.sendNamedTransaction('http://unused.invalid', { ...keySpec, account: v.account, keyName: 'other' }, v.account, 'second', '{}', '{}'), /not the account's key of that name/);

  // A plain signer still signs plainly.
  const plain = await k.signForged('http://unused.invalid', new k.InMemorySigner(pair.secretKey), '00'.repeat(40), []);
  assert.equal(typeof plain.signature, 'string');
  assert.equal(plain.sbytes.length, 80 + 128);

  console.log('PASS keyring: Viennanet add_key rebuilt, proofs of every scheme, stateful signers');
})().catch((e) => { console.error('FAIL keyring:', e); process.exit(1); });
