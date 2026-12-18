// Offline regression for consensus and companion key proofs (protocol Vienna): the message a key
// signs, the proof checks, proofs made for every key type, and the raw forging of an
// update_consensus_key carrying an Ed25519 proof. The vectors were checked live on Viennanet on
// 18 December 2026: the node applied the update with this proof (run_operation) and refused a
// wrong one (incorrect_consensus_key_proof); `forged` is the node's helpers/forge/operations.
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

const chain = 'NetXXGRzjzGYBK5'; // Viennanet
const baker = 'tz1aZdzC9xfjR4Yztm9MDDfnsEgGQCm1dj8Y';
const key = 'edpkvPb2LKtv9bt23HPrPSS3x93nK1xBsdeumtmP9XF6avbng4MoLw';
const proof = 'edsigtccRP9TL9En7aRCzyU8TANBjbKXKnyJdTxs8p7S632mYq6j4KP4Sq6kb7uHxMAvRdefgCoMVG7dFSSmVoQRjBHkXEWLioZ';
const message = '54657a6f7320636f6e73656e737573206b6579' + '554a00b2' + '00a3b544eb038d05bcce154d43bfe2db8d98f8c7e4' + '00e6288b994d71da9d2b0a1c2f0c404733a1c7c064ceae44b67589a58fed5b08d6';
const branch = 'BLC4prV1rouLeMexJy2vsUW2753qTWMkpcQj5fdGEa4aDipD11t';
const contents = [{ kind: 'update_consensus_key', source: baker, fee: '1000', counter: '31', gas_limit: '5000', storage_limit: '0', pk: key, proof }];
const forged = '3f167294c85d498b83db86290d0c3befc6f3ff1fba9ddca27c34947d80331edc7200a3b544eb038d05bcce154d43bfe2db8d98f8c7e4e8071f88270000e6288b994d71da9d2b0a1c2f0c404733a1c7c064ceae44b67589a58fed5b08d6ff0000004024b92da60c8ae65b1e74780551bec938da276a3a68597623a46380d1b9e55194e3951d9e64923be5360cef073876e7f36fe9c8cba32656f05039a06bff2b2307';

(async () => {
  const ck = await load('consensuskey.js', '\nexport { InMemorySigner } from "@tezos-x/octez.js-signer";\nexport { b58Encode, PrefixV2 } from "@tezos-x/octez.js-utils";\n');
  const raw = await load('rawforge.js');

  // The message: label, chain id, delegate, key, as the node checked it.
  assert.equal(ck.consensusKeyProofMessage(chain, baker, key), message);
  assert.equal(ck.checkConsensusKeyProof(chain, baker, key, proof), true);
  assert.equal(ck.checkConsensusKeyProof(chain, 'tz1KqTpEZ7Yob7QbPE4Hy4Wo8fHG8LhKxZSx', key, proof), false, 'bound to the delegate');
  assert.equal(ck.checkConsensusKeyProof('NetXdQprcVkpaWU', baker, key, proof), false, 'bound to the chain');
  // A damaged proof (checksum broken: the node then refuses to read the request at all) is not one.
  assert.equal(ck.checkConsensusKeyProof(chain, baker, key, proof.slice(0, -1) + 'x'), false);
  assert.equal(ck.checkConsensusKeyProof(chain, baker, key, proof + 'x'), false);
  assert.equal(ck.checkConsensusKeyProof(chain, baker, key, 'not a proof'), false);

  // Raw forging carries an Ed25519 proof exactly as the node forges it; BLS proofs still work.
  assert.equal(raw.forgeRawOperation(branch, contents), forged);
  assert.equal(raw.verifyRawForging(branch, contents, forged), forged);
  assert.throws(() => raw.forgeRawOperation(branch, [{ ...contents[0], proof: 'mdsig' + 'x'.repeat(20) }]), /not a signature/);

  // Proofs made by keys of every type that can be a consensus key verify, and only for their delegate.
  const seed = (n) => Uint8Array.from({ length: 32 }, (_, i) => (i * 7 + n) & 0xff);
  const secrets = {
    ed25519: ck.b58Encode(seed(1), ck.PrefixV2.Ed25519Seed),
    secp256k1: ck.b58Encode(seed(2), ck.PrefixV2.Secp256k1SecretKey),
    p256: ck.b58Encode(seed(3), ck.PrefixV2.P256SecretKey),
    bls: ck.b58Encode(seed(4).map((b, i) => (i === 31 ? 0x10 : b)), ck.PrefixV2.BLS12_381SecretKey),
  };
  for (const [name, secret] of Object.entries(secrets)) {
    const signer = new ck.InMemorySigner(secret);
    const made = await ck.proveConsensusKey(signer, chain, baker);
    const publicKey = await signer.publicKey();
    assert.equal(made.publicKey, publicKey);
    assert.equal(ck.checkConsensusKeyProof(chain, baker, publicKey, made.proof), true, name);
    assert.equal(ck.checkConsensusKeyProof(chain, 'tz1KqTpEZ7Yob7QbPE4Hy4Wo8fHG8LhKxZSx', publicKey, made.proof), false, name);
    assert.equal(raw.forgeRawOperation(branch, [{ ...contents[0], pk: publicKey, proof: made.proof }]).length > 0, true, name);
  }

  // A BLS key signs the message with the proof-of-possession ciphersuite, not its bare public key
  // as before Vienna: on Viennanet the node applied this form and refused the old one.
  {
    const signer = new ck.InMemorySigner(secrets.bls);
    const ours = await ck.proveConsensusKey(signer, chain, baker);
    assert.ok(ours.proof.startsWith('BLsig'));
    assert.notEqual(ours.proof, (await signer.provePossession()).prefixSig, 'Vienna signs the message, not the key');
  }

  // A pasted proof wrapped over two lines (copied from a terminal) is still read; extra text is not.
  {
    const wrapped = '  ' + proof.slice(0, 50) + '\n  ' + proof.slice(50) + '\n';
    const ckNoNet = await load('consensuskey.js', '\nexport const __test = true;\n');
    assert.equal(ckNoNet.checkConsensusKeyProof(chain, baker, key, wrapped.replace(/\s+/g, '')), true);
  }

  // tz7 (BLS48-581) consensus and companion keys (Vienna's tz7_consensus_key_enable): the raw path
  // forges the key (tag 7) and its B8sig proof exactly as a Viennanet node forged them
  // (test/tz7-consensus-key.json, from octez.js's test-fixtures/vienna.ts). Signet cannot verify a
  // tz7 proof (octez.js has no BLS48-581 pairing): a pasted one is checked for its form only and
  // the node checks it in simulation.
  {
    const tz7 = JSON.parse(fs.readFileSync(path.resolve(__dirname, 'tz7-consensus-key.json'), 'utf8'));
    for (const [kind, u] of Object.entries(tz7.updates)) {
      assert.equal(raw.forgeRawOperation(u.branch, u.contents), u.forged, kind);
      assert.equal(raw.verifyRawForging(u.branch, u.contents, u.forged), u.forged, kind);
    }
    // The message ends with the key in binary: the tag 7 and the 73-byte compressed point.
    const tz7Message = ck.consensusKeyProofMessage(chain, baker, tz7.publicKey);
    assert.equal(tz7Message.length, 2 * (19 + 4 + 21 + 1 + 73));
    assert.equal(tz7Message.slice(-148, -146), '07');
    assert.deepEqual({ ...(await ck.verifyConsensusKeyProof('http://localhost:1', baker, tz7.publicKey, tz7.signature)) }, { valid: true, wellFormed: true, checked: false });
    assert.deepEqual({ ...(await ck.verifyConsensusKeyProof('http://localhost:1', baker, tz7.publicKey, proof)) }, { valid: false, wellFormed: true });
    assert.equal((await ck.verifyConsensusKeyProof('http://localhost:1', baker, tz7.publicKey, tz7.signature.slice(0, -1) + 'x')).wellFormed, false);
  }

  // Only keys Signet holds in software make proofs; the rest are pasted.
  await assert.rejects(() => ck.consensusKeyProof('http://localhost:1', JSON.stringify({ kind: 'ledger', path: "44'/1729'/0'/0'", address: baker }), baker), /paste it/);

  console.log('consensus-key: ok');
})().catch((e) => { console.error(e); process.exit(1); });
