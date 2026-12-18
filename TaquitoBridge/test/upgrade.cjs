// Offline regression for the upgrade of an account to a stateful account (protocol Vienna). The
// vector is an upgrade Viennanet applied (vienna-upgrade.json: opR6NHnz8VXK…, level 20376, its
// parameter as the node returned it), so the parameter, the proof and the acknowledgment here
// are the chain's, not ours. Then a fresh SLH-DSA rescue key signs an upgrade end to end.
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

const v = JSON.parse(fs.readFileSync(path.resolve(__dirname, 'vienna-upgrade.json'), 'utf8'));

(async () => {
  const up = await load('upgrade.js', `
export { InMemorySigner } from "@tezos-x/octez.js-signer";
export { b58Encode, PrefixV2, verifySignature, upgradeConsentStatement, packUpgradeConsent, verifyRescueKeyProof, verifyUpgradeConsent } from "@tezos-x/octez.js-utils";
export { generateKeyPair, encryptSecretKey, inspectSecretKey } from "./index.js";
`);

  // The parameter of the applied upgrade, rebuilt from its three values.
  const params = up.upgradeParams(v.rescuePublicKey, v.rescueProof, v.acknowledgment);
  assert.equal(params.to, 'KT1UpgradeToStatefuLAccountNow2YZN5k');
  assert.equal(params.amount, 0);
  assert.deepEqual(JSON.parse(JSON.stringify(params.parameter)), v.parameter);

  // The statement and its PACK, as the node packed them.
  const consent = { account: v.account, chainId: v.chainId, rescuePublicKey: v.rescuePublicKey };
  assert.equal(up.upgradeConsentStatement(consent), v.statement);
  assert.equal(up.packUpgradeConsent(consent), v.packedStatement);

  // Not a rescue key, not a signature: refused before anything is sent.
  assert.throws(() => up.upgradeParams(v.publicKey, v.rescueProof, v.acknowledgment));
  assert.throws(() => up.upgradeParams(v.rescuePublicKey, v.acknowledgment, v.acknowledgment));

  // A rescue key made as Signet makes one: SLsk, SLpk, a tz6 address, and encrypted as SLesk.
  const key = await up.generateKeyPair('slhdsa');
  assert.match(key.secretKey, /^SLsk/);
  assert.match(key.publicKey, /^SLpk/);
  assert.match(key.address, /^tz6/);
  const encrypted = up.encryptSecretKey(key.secretKey, 'rescue me');
  assert.match(encrypted, /^SLesk/);
  const opened = await up.inspectSecretKey(encrypted, 'rescue me');
  assert.equal(opened.publicKey, key.publicKey);
  assert.equal(opened.address, key.address);
  assert.equal((await up.inspectSecretKey(encrypted)).needsPassphrase, true);

  // The two signatures of an upgrade, made the way signAccountUpgrade makes them, for the
  // account of the vector on its chain (signAccountUpgrade itself asks the node for the chain).
  const account = new up.InMemorySigner(up.b58Encode(crypto.randomBytes(32), up.PrefixV2.Ed25519Seed));
  const address = await account.publicKeyHash();
  const rescue = new up.InMemorySigner(encrypted, 'rescue me');
  const ours = { account: address, chainId: v.chainId, rescuePublicKey: key.publicKey };
  const { prefixSig: proof } = await rescue.sign(
    // "Tezos proof of possession" ‖ chain ‖ account ‖ key, the message every keyring key signs.
    Buffer.from('Tezos proof of possession').toString('hex')
      + Buffer.from(require('bs58check').decode(v.chainId)).subarray(3).toString('hex')
      + '00' + Buffer.from(require('bs58check').decode(address)).subarray(3).toString('hex')
      + '05' + Buffer.from(require('bs58check').decode(key.publicKey)).subarray(4).toString('hex'));
  assert.match(proof, /^SLsig/);
  assert.equal(up.verifyRescueKeyProof({ ...ours, proof }), true, 'our message is the one octez.js checks');
  assert.equal(up.verifyRescueKeyProof({ ...ours, chainId: 'NetXdQprcVkpaWU', proof }), false, 'bound to the chain');
  const { prefixSig: ack } = await account.sign(up.packUpgradeConsent(ours));
  assert.equal(up.verifyUpgradeConsent({ ...ours, publicKey: await account.publicKey(), signature: ack }), true);
  // The chain's own acknowledgment and proof verify too.
  assert.equal(up.verifyUpgradeConsent({ ...consent, publicKey: v.publicKey, signature: v.acknowledgment }), true);
  assert.equal(up.verifyRescueKeyProof({ ...consent, proof: v.rescueProof }), true);
  // Our parameter has the shape of the chain's: the 33-byte key, a 7856-byte proof, a 64-byte acknowledgment.
  const mine = up.upgradeParams(key.publicKey, proof, ack).parameter.value;
  assert.equal(mine.args[0].bytes.length, 2 * 33);
  assert.equal(mine.args[1].args[0].bytes.length, 2 * 7856);
  assert.equal(mine.args[1].args[1].bytes.length, 2 * 64);
  assert.equal(mine.args[1].args[0].bytes.length, v.parameter.value.args[1].args[0].bytes.length);

  console.log('PASS upgrade: the applied Viennanet upgrade rebuilt, its statement packed, an SLH-DSA rescue key made, encrypted, opened and signing');
})().catch((e) => { console.error('FAIL upgrade:', e); process.exit(1); });
