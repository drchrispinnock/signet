// Offline checks for the WalletConnect wallet library (src/walletconnect). Vectors are the ones
// the Swift suite uses: computed with @noble/* and @walletconnect/relay-auth 1.1.0 (MIT), viem
// for EIP-191/EIP-712, and the ERC-6492 wrap from the Etherlink alias notes; none from this code.
const assert = require('node:assert/strict');
const fs = require('node:fs');
const vm = require('node:vm');
const path = require('node:path');
const crypto = require('node:crypto');
const { build } = require('esbuild');

async function load() {
  const result = await build({ entryPoints: [path.resolve(__dirname, '../src/walletconnect/index.js')], bundle: true, write: false, format: 'iife', globalName: 'WC', platform: 'browser', target: 'safari17' });
  const context = { console, TextEncoder, TextDecoder, crypto: crypto.webcrypto, setTimeout, clearTimeout, BigInt, Math, Date };
  vm.createContext(context); vm.runInContext(result.outputFiles[0].text, context); return context.WC;
}

const hex = (b) => Buffer.from(b).toString('hex');
const URI = 'wc:7f6e504bfad60b485450578e05678ed3e8e8c4751d3c6160be17160d63ec90f9@2?relay-protocol=irn&symKey=587d5484ce2a2a6ee3ba1962fdd7e8588e06200c46823bd18fbd67def96ad303&expiryTimestamp=1765360300';
const MAIL = '{"types":{"EIP712Domain":[{"name":"name","type":"string"},{"name":"version","type":"string"},{"name":"chainId","type":"uint256"},{"name":"verifyingContract","type":"address"}],"Person":[{"name":"name","type":"string"},{"name":"wallet","type":"address"}],"Mail":[{"name":"from","type":"Person"},{"name":"to","type":"Person"},{"name":"contents","type":"string"}]},"primaryType":"Mail","domain":{"name":"Ether Mail","version":"1","chainId":1,"verifyingContract":"0xCcCCccccCCCCcCCCCCCcCcCccCcCCCcCcccccccC"},"message":{"from":{"name":"Cow","wallet":"0xCD2a3d9F938E13CD947Ec05AbC7FE734Df8DD826"},"to":{"name":"Bob","wallet":"0xbBbBBBBbbBBBbbbBbbBbbbbBBbBbbbbBbBbbBBbB"},"contents":"Hello, Bob!"}}';
const PERMIT = '{"domain":{"name":"Token","version":"1","chainId":42793,"verifyingContract":"0x1111111111111111111111111111111111111111","salt":"0x2222222222222222222222222222222222222222222222222222222222222222"},"types":{"EIP712Domain":[{"name":"name","type":"string"},{"name":"version","type":"string"},{"name":"chainId","type":"uint256"},{"name":"verifyingContract","type":"address"},{"name":"salt","type":"bytes32"}],"Permit":[{"name":"owner","type":"address"},{"name":"spender","type":"address"},{"name":"value","type":"uint256"},{"name":"nonce","type":"uint256"},{"name":"deadline","type":"uint256"},{"name":"ok","type":"bool"},{"name":"tag","type":"bytes32"},{"name":"data","type":"bytes"},{"name":"ids","type":"uint8[]"},{"name":"delta","type":"int256"},{"name":"legs","type":"Leg[]"}],"Leg":[{"name":"to","type":"address"},{"name":"amount","type":"uint128"}]},"primaryType":"Permit","message":{"owner":"0x2222222222222222222222222222222222222222","spender":"0x3333333333333333333333333333333333333333","value":"1000000000000000000000","nonce":7,"deadline":"0xffffffff","ok":true,"tag":"0xabababababababababababababababababababababababababababababababab","data":"0xdeadbeef","ids":[1,2,3],"delta":"-5","legs":[{"to":"0x4444444444444444444444444444444444444444","amount":"10"},{"to":"0x5555555555555555555555555555555555555555","amount":20}]}}';
const WRAPPED = '000000000000000000000000ff00000000000000000000000000000000000007000000000000000000000000000000000000000000000000000000000000006000000000000000000000000000000000000000000000000000000000000002000000000000000000000000000000000000000000000000000000000000000164bfe88b4b000000000000000000000000000000000000000000000000000000000000006000000000000000000000000000000000000000000000000000000000000000a00000000000000000000000000000000000000000000000000000000000000100000000000000000000000000000000000000000000000000000000000000000574657a6f730000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000024747a31565355723877774e684c417a656d706f6368356436684c5269546838436a636a620000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000366564706b75426b6e5732386e5737324b4736526f48745957377031325436474b63376e4162775958356d38576439734456433979617600000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000040777777777777777777777777777777777777777777777777777777777777777777777777777777777777777777777777777777777777777777777777777777776492649264926492649264926492649264926492649264926492649264926492';

function base58check(prefix, payload) {
  const body = Buffer.from([...prefix, ...payload]);
  const check = crypto.createHash('sha256').update(crypto.createHash('sha256').update(body).digest()).digest().subarray(0, 4);
  const B58 = '123456789ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz';
  let n = BigInt('0x' + Buffer.concat([body, check]).toString('hex')), out = '';
  while (n > 0n) { out = B58[Number(n % 58n)] + out; n /= 58n; }
  for (const b of body) { if (b === 0) out = '1' + out; else break; }
  return out;
}

class FakeTransport {
  constructor() { this.published = []; this.approvals = []; this.subscribed = []; this.started = null; }
  start(topics) { this.started = topics; }
  stop() {}
  async subscribe(t) { this.subscribed.push(t); }
  unsubscribe() {}
  async publish(topic, message, opts) { this.published.push({ topic, message, ...opts }); }
  async approveSession(a) { this.approvals.push(a); }
}

(async () => {
  const WC = await load();

  // ---- protocol -----------------------------------------------------------------------------
  const uri = WC.parsePairingURI(URI);
  assert.equal(uri.topic, '7f6e504bfad60b485450578e05678ed3e8e8c4751d3c6160be17160d63ec90f9');
  assert.equal(uri.symKey, '587d5484ce2a2a6ee3ba1962fdd7e8588e06200c46823bd18fbd67def96ad303');
  assert.equal(uri.expiry, 1765360300);
  assert.equal(WC.parsePairingURI('https://example.org/wc?uri=' + encodeURIComponent(URI)).topic, uri.topic);
  assert.equal(WC.parsePairingURI(URI.replace('wc:', 'wc://')).symKey, uri.symKey);
  assert.throws(() => WC.parsePairingURI('wc:8a5e5bdc-a0e4-4702-ba63-8f1a5655744f@1?bridge=x&key=41'), (e) => e.code === 'oldVersion');
  assert.throws(() => WC.parsePairingURI('wc:7f6e504bfad60b485450578e05678ed3e8e8c4751d3c6160be17160d63ec90f9@2?relay-protocol=irn'), (e) => e.code === 'notAPairingURI');
  assert.throws(() => WC.parsePairingURI('tz1VSUr8wwNhLAzempoch5d6hLRiTh8Cjcjb'), (e) => e.code === 'notAPairingURI');

  const key = WC.sessionKey('11'.repeat(32), '0faa684ed28867b97f4a6a2dee5df8ce974e76b7018e3f22a1c4cf2678570f20');
  assert.equal(key, 'dc5774cb6f12055709d3faed4fbe6b36f192c9a610a9fa0ad748c9f89975083f');
  assert.equal(WC.sessionKey('22'.repeat(32), '7b4e909bbe7ffe44c465a220037d608ee35897d31ef972f07f74892cb0f73f13'), key);
  assert.equal(WC.topicFor(key), 'b2bfbfd11c76cffd30bfd6c29163d24eeb5612ad7280ef7fea544d406a81f084');

  const sealed = WC.seal('{"id":1,"jsonrpc":"2.0","result":true}', key, '000102030405060708090a0b');
  assert.equal(sealed, 'AAABAgMEBQYHCAkKC/zfm7WIw5iWzJ6IIJ1DVul16tV/66Aor95Yf+REOQbyvNRgUczGZ+rNbUBti7kDU4g6Veb2Fw==');
  assert.equal(WC.open(sealed, key), '{"id":1,"jsonrpc":"2.0","result":true}');
  assert.equal(WC.open(WC.seal('hi', key), key), 'hi');
  assert.throws(() => WC.open(sealed, '01'.repeat(32)), (e) => e.code === 'cannotDecrypt');
  assert.throws(() => WC.open('AAEC', key), (e) => e.code === 'badEnvelope');

  // Ed25519 is deterministic here, so the whole token matches relay-auth's.
  const token = WC.relayToken('33'.repeat(32), { subject: 'ab'.repeat(32), issuedAt: 1765360000 });
  assert.equal(token, 'eyJhbGciOiJFZERTQSIsInR5cCI6IkpXVCJ9.eyJpc3MiOiJkaWQ6a2V5Ono2TWtnNDlOdFFSMkx5WVJEQ1FGSzR3MVZWSHFoeXBaU1NSbzdIc3l1TjdTVjd2NSIsInN1YiI6ImFiYWJhYmFiYWJhYmFiYWJhYmFiYWJhYmFiYWJhYmFiYWJhYmFiYWJhYmFiYWJhYmFiYWJhYmFiYWJhYmFiYWIiLCJhdWQiOiJ3c3M6Ly9yZWxheS53YWxsZXRjb25uZWN0Lm9yZyIsImlhdCI6MTc2NTM2MDAwMCwiZXhwIjoxNzY1NDQ2NDAwfQ.HG6IePmCnFEdPrUl3GRrVhCR2EOeO6ERdVBHvCmsx5kh3poVZXVF4nVy3KChggEefeiCF2xy8YUvneebPgWCAQ');

  // Ids past 2^53 survive exactly; an inner "id" keeps its number.
  const rpc = WC.parseRPC('{"id":1765360000123456789,"jsonrpc":"2.0","method":"x","params":{"message":{"id":12}}}');
  assert.equal(rpc.id, '1765360000123456789');
  assert.equal(rpc.params.message.id, 12);
  assert.equal(WC.stringifyRPC(WC.rpcResult(rpc.id, true)), '{"id":1765360000123456789,"jsonrpc":"2.0","result":true}');
  assert.equal(WC.parseRPC('{"jsonrpc":"2.0","params":{"id":3},"id":42}').id, '42');

  // ---- EVM ----------------------------------------------------------------------------------
  assert.equal(hex(WC.personalMessageHash(new TextEncoder().encode('hello world'))), 'd9eba16ed0ecae432b71fe008c98cc872bb4cc214d3220a36f365326cf807d68');
  const mail = WC.readTypedData(MAIL);
  assert.equal(hex(WC.hashStruct(mail, 'EIP712Domain', mail.domain)), 'f2cee375fa42b42143804025fc449deafd50cc031ca257e0b194a650a912090f');
  assert.equal(hex(WC.hashStruct(mail, 'Mail', mail.message)), 'c52c0ee5d84264471806290a3f2c4cecfc5490626bf912d01f240d7a274b371e');
  assert.equal(hex(WC.typedDataHash(mail)), 'be609aee343fb3c4b28e1df9e632fca64fcfaede20f02e86244efddf30957bd2');
  const implicit = MAIL.replace('"EIP712Domain":[{"name":"name","type":"string"},{"name":"version","type":"string"},{"name":"chainId","type":"uint256"},{"name":"verifyingContract","type":"address"}],', '');
  assert.equal(hex(WC.typedDataHash(WC.readTypedData(implicit))), 'be609aee343fb3c4b28e1df9e632fca64fcfaede20f02e86244efddf30957bd2');
  assert.equal(hex(WC.typedDataHash(WC.readTypedData(PERMIT))), '0ad4bdcd92bad98663270f99a85d362feae08ac5cf50ac8e524b6375395b5c8f');

  assert.throws(() => WC.integerWord('256', 8, false, 'x'));
  assert.equal(WC.integerWord('255', 8, false, 'x')[31], 255);
  assert.equal(WC.integerWord('-128', 8, true, 'x')[31], 0x80);
  assert.throws(() => WC.integerWord('-129', 8, true, 'x'));
  assert.throws(() => WC.integerWord('128', 8, true, 'x'));
  assert.throws(() => WC.integerWord('-1', 8, false, 'x'));
  assert.equal(hex(WC.integerWord('-1', 256, true, 'x')), 'ff'.repeat(32));

  assert.equal(hex(WC.wrapForUnmaterializedAlias(new Uint8Array(64).fill(0x77), 'tz1VSUr8wwNhLAzempoch5d6hLRiTh8Cjcjb', 'edpkuBknW28nW72KG6RoHtYW7p12T6GKc7nAbwYX5m8Wd9sDVC9yav')), WRAPPED);
  const raw = Array.from({ length: 64 }, (_, i) => i);
  for (const prefix of [[9, 245, 205, 134, 18], [13, 115, 101, 19, 63], [54, 240, 44, 52], [4, 130, 43]]) {
    assert.deepEqual([...WC.rawTezosSignature(base58check(prefix, raw))], raw);
  }
  assert.throws(() => WC.rawTezosSignature(base58check([9, 245, 205, 134, 18], raw).slice(0, -1) + '1'));

  assert.equal(WC.weiToMutez('0xde0b6b3a7640000'), 1000000);
  assert.equal(WC.weiToMutez('1000000000000'), 1);
  assert.equal(WC.weiToMutez(undefined), 0);
  assert.throws(() => WC.weiToMutez('1'), (e) => e.code === -32602);
  const tx = WC.readEvmRequest('eth_sendTransaction', [{ from: '0xAbC0000000000000000000000000000000000001', to: '0x1111111111111111111111111111111111111111', data: '0xa9059cbb', value: '0xe8d4a51000' }]);
  assert.equal(tx.to, '0x1111111111111111111111111111111111111111'); assert.equal(tx.data, 'a9059cbb'); assert.equal(tx.mutez, 1);
  assert.throws(() => WC.readEvmRequest('eth_sendTransaction', [{ data: '0x6080' }]));
  const ps = WC.readEvmRequest('personal_sign', ['0x68656c6c6f20776f726c64', '0xABC0000000000000000000000000000000000001']);
  assert.equal(ps.digest, 'd9eba16ed0ecae432b71fe008c98cc872bb4cc214d3220a36f365326cf807d68');
  assert.equal(WC.readEvmRequest('personal_sign', ['0xabc0000000000000000000000000000000000001', 'hello world']).digest, ps.digest);
  const td = WC.readEvmRequest('eth_signTypedData_v4', ['0xabc0000000000000000000000000000000000001', MAIL]);
  assert.equal(td.domainChainId, 1); assert.equal(td.domainName, 'Ether Mail');
  assert.equal(WC.readEvmRequest('eth_sign', []).kind, 'unsupported');
  // op hash (prefix 5,116) → keccak("evm" ‖ 32 bytes)
  const op = base58check([5, 116], new Array(32).fill(7));
  const { keccak_256 } = await import('@noble/hashes/sha3.js');
  assert.equal(WC.evmTransactionHash(op), '0x' + hex(keccak_256(Buffer.concat([Buffer.from('evm'), Buffer.alloc(32, 7)]))));
  assert.throws(() => WC.evmTransactionHash('tz1VSUr8wwNhLAzempoch5d6hLRiTh8Cjcjb'));
  // A pairing code past its expiry is refused before anything is subscribed.
  const late = new WC.WalletConnectWallet({ storage: { load: () => null, save: () => {} }, metadata: {}, now: () => 1765360301000 });
  late.attach(new FakeTransport());
  await assert.rejects(late.pair(URI), (e) => e.code === 'expired');

  // ---- wallet engine against a simulated dApp -------------------------------------------------
  let saved = null, events = [];
  const now = 1765360000000;
  const wallet = new WC.WalletConnectWallet({ storage: { load: () => saved, save: (t) => { saved = t; } }, metadata: { name: 'Signet', description: '', url: 'https://signetwallet.org', icons: [] }, onEvent: (e) => events.push(e), now: () => now });
  const transport = new FakeTransport();
  wallet.attach(transport);
  await wallet.pair(URI);
  assert.deepEqual(transport.subscribed, [uri.topic]);

  const dapp = WC.newKeyPair();
  const propose = (id, params) => wallet.handleDelivery({ topic: uri.topic, message: WC.seal(WC.stringifyRPC(WC.rpcRequest(id, 'wc_sessionPropose', params)), uri.symKey) });
  await propose('1765360000000001', {
    proposer: { publicKey: dapp.publicKey, metadata: { name: 'Swap', url: 'https://swap.example', icons: ['https://swap.example/i.png', 'http://bad'] } },
    requiredNamespaces: { eip155: { chains: ['eip155:42793'], methods: ['eth_sendTransaction', 'wallet_addEthereumChain'], events: ['chainChanged'] } },
    optionalNamespaces: { eip155: { chains: ['eip155:1'], methods: [], events: [] } },
    relays: [{ protocol: 'irn' }],
  });
  assert.equal(wallet.proposals.length, 1);
  assert.deepEqual([...wallet.proposals[0].metadata.icons], ['https://swap.example/i.png']);
  assert.deepEqual([...wallet.proposals[0].requestedChains], [42793, 1]);

  const alias = '0xAbC0000000000000000000000000000000000001';
  const session = await wallet.approve('1765360000000001', { account: 'tz1VSUr8wwNhLAzempoch5d6hLRiTh8Cjcjb', alias, chainId: 42793 });
  assert.equal(transport.approvals.length, 1);
  const a = transport.approvals[0];
  const answer = WC.parseRPC(WC.open(a.proposalResponse, uri.symKey));
  assert.equal(answer.id, '1765360000000001');
  const sym = WC.sessionKey(dapp.privateKey, answer.result.responderPublicKey);
  assert.equal(a.sessionTopic, WC.topicFor(sym));
  assert.equal(session.topic, a.sessionTopic);
  const settle = WC.parseRPC(WC.open(a.settlement, sym));
  assert.equal(settle.method, 'wc_sessionSettle');
  assert.deepEqual([...settle.params.namespaces.eip155.accounts], ['eip155:42793:' + alias.toLowerCase()]);
  assert.ok(settle.params.namespaces.eip155.methods.includes('wallet_addEthereumChain'), 'required methods are listed');
  assert.ok(!JSON.parse(saved).sessions[0].acknowledged);
  await wallet.handleDelivery({ topic: session.topic, message: WC.seal(WC.stringifyRPC(WC.rpcResult(settle.id, true)), sym) });
  assert.ok(JSON.parse(saved).sessions[0].acknowledged);

  // The state survives a restart and the engine listens again on its topics.
  const again = new WC.WalletConnectWallet({ storage: { load: () => saved, save: () => {} }, metadata: {}, now: () => now });
  const t2 = new FakeTransport(); again.attach(t2); again.start();
  assert.deepEqual([...t2.started].sort(), [uri.topic, session.topic].sort());

  const request = async (id, method, params, chainId = 'eip155:42793') => {
    transport.published = [];
    await wallet.handleDelivery({ topic: session.topic, message: WC.seal(WC.stringifyRPC(WC.rpcRequest(id, 'wc_sessionRequest', { request: { method, params }, chainId })), sym) });
    return transport.published.map((p) => WC.parseRPC(WC.open(p.message, sym)));
  };
  assert.deepEqual([...(await request('11', 'eth_accounts', []))[0].result], [alias.toLowerCase()]);
  assert.equal((await request('12', 'eth_chainId', []))[0].result, '0xa729');
  assert.equal((await request('13', 'eth_sign', [alias, '0x00']))[0].error.code, 4200);
  assert.equal((await request('14', 'eth_chainId', [], 'eip155:1'))[0].error.code, 4902);
  assert.equal((await request('15', 'personal_sign', ['0x00', '0x' + '22'.repeat(20)]))[0].error.code, 4100);
  assert.equal((await request('16', 'wallet_switchEthereumChain', [{ chainId: '0x1' }]))[0].error.code, 4902);
  assert.equal((await request('17', 'eth_signTypedData_v4', [alias, MAIL]))[0].error.code, -32602, 'typed data for another chain');

  // A signature request waits for the host; the reply is the raw 64 bytes (wrapped: no code yet).
  assert.equal((await request('18', 'personal_sign', ['0x68656c6c6f20776f726c64', alias])).length, 0);
  const pending = wallet.requests[0];
  assert.equal(pending.kind, 'personalSign'); assert.equal(pending.digest, ps.digest);
  transport.published = [];
  await wallet.respondSignature(pending.key, base58check([9, 245, 205, 134, 18], new Array(64).fill(0x77)), { publicKey: 'edpkuBknW28nW72KG6RoHtYW7p12T6GKc7nAbwYX5m8Wd9sDVC9yav', aliasHasCode: true });
  assert.equal(WC.parseRPC(WC.open(transport.published[0].message, sym)).result, '0x' + '77'.repeat(64));
  assert.equal(transport.published[0].tag, 1109);

  // A transaction is answered with the EVM hash of the operation.
  await request('19', 'eth_sendTransaction', [{ from: alias, to: '0x1111111111111111111111111111111111111111', value: '0xe8d4a51000' }]);
  transport.published = [];
  const hash = await wallet.respondTransaction(wallet.requests[0].key, op);
  assert.equal(WC.parseRPC(WC.open(transport.published[0].message, sym)).result, hash);

  // The dApp disconnects; the session is gone.
  await wallet.handleDelivery({ topic: session.topic, message: WC.seal(WC.stringifyRPC(WC.rpcRequest('21', 'wc_sessionDelete', { code: 6000, message: 'bye' })), sym) });
  assert.equal(wallet.sessions.length, 0);

  console.log('walletconnect: ok');
})().catch((e) => { console.error(e); process.exit(1); });
