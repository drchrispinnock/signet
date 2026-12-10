// Disconnecting a dApp tells it (S04 follow-up): the wallet sends Octez Connect's disconnect
// message before it drops the peer, and only when the dApp has no grant left. Offline: the SDK's
// WalletClient is replaced by a recorder; no relay is contacted.
const assert = require('node:assert/strict');
const fs = require('node:fs');
const vm = require('node:vm');
const path = require('node:path');
const crypto = require('node:crypto');
const {build} = require('esbuild');

async function load() {
  let source = fs.readFileSync(path.resolve(__dirname, '../src/octezconnect.js'), 'utf8');
  const before = 'import { WalletClient } from "@tezos-x/octez.connect-wallet";';
  assert.ok(source.includes(before));
  source = source.replace(before, 'const WalletClient = globalThis.FakeWallet;');
  const result = await build({stdin:{contents:source,resolveDir:path.resolve(__dirname,'../src'),sourcefile:'octezconnect.js'},bundle:true,write:false,format:'iife',globalName:'API',platform:'browser',target:'safari17'});
  const context = {console:{log(){},warn(){},error(){}},Buffer,URL,Headers,Request,Response,TextEncoder,TextDecoder,crypto:crypto.webcrypto,setTimeout,clearTimeout,
    FakeWallet:Wallet,fetch:async()=>{throw Error('network prohibited');},
    __signet:{storageGet(){return null;},storageSet(){},storageDelete(){},octezConnectEvent(){}}};
  vm.createContext(context);vm.runInContext(result.outputFiles[0].text,context);return context.API;
}

class Wallet {
  constructor(){Wallet.last=this;this.log=[];this.peers=[];this.permissions=[];this.failSend=false;}
  async init(){} async connect(){}
  get transport(){return Promise.resolve({disconnect:async()=>{}});}
  async getPeers(){return this.peers.slice();}
  async getPermissions(){return this.permissions.slice();}
  async removePermission(account, sender){this.log.push(`revoke ${account}`);this.permissions=this.permissions.filter(p=>!(p.accountIdentifier===account&&p.senderId===sender));}
  async sendDisconnectToPeer(peer){if(this.failSend)throw Error('relay unreachable');this.log.push(`tell ${peer.senderId}`);}
  async removePeer(peer, send){this.log.push(`drop ${peer.senderId}${send?' +sdk-tell':''}`);this.peers=this.peers.filter(p=>p!==peer);}
  async removeAllPeers(send){this.log.push(`drop all${send?' +sdk-tell':''}`);this.peers=[];}
  async removeAllPermissions(){this.log.push('revoke all');this.permissions=[];}
}

(async()=>{
  const api = await load();
  await api.octezConnectStart('fixture','',false);
  const w = Wallet.last;
  const grant = (account, sender) => ({accountIdentifier:account, senderId:sender, appMetadata:{senderId:sender}});
  w.peers=[{senderId:'A',publicKey:'x'},{senderId:'B',publicKey:'y'}];
  w.permissions=[grant('a1','A'),grant('a2','A'),grant('b1','B')];

  // A dApp with another grant left stays paired and is not told.
  let r = await api.octezConnectDisconnect('a1','A');
  assert.equal(r.ended,false);
  assert.deepEqual(w.log,['revoke a1']);

  // Its last grant ends the session: told first, then dropped (never the SDK's tell-after-drop).
  w.log=[];
  r = await api.octezConnectDisconnect('a2','A');
  assert.equal(r.ended,true); assert.equal(r.told,true);
  assert.deepEqual(w.log,['revoke a2','tell A','drop A']);
  console.log('PASS: disconnecting a dApp\'s last grant sends it a disconnect before its peer is dropped; other grants keep it paired');

  // A relay that does not take the message still ends the session here.
  w.log=[]; w.failSend=true;
  r = await api.octezConnectDisconnect('b1','B');
  assert.equal(r.ended,true); assert.equal(r.told,false);
  assert.deepEqual(w.log,['revoke b1','drop B']);
  console.log('PASS: an undelivered disconnect still drops the peer');

  // Disconnect all tells every dApp, then drops them all.
  w.failSend=false; w.log=[];
  w.peers=[{senderId:'C'},{senderId:'D'}]; w.permissions=[grant('c1','C')];
  r = await api.octezConnectRemoveAll();
  assert.equal(r.told,2); assert.equal(r.peers,2);
  assert.deepEqual(w.log,['tell C','tell D','drop all','revoke all']);
  console.log('PASS: Disconnect all tells every dApp before dropping the peers');
})().catch((e)=>{console.error(e);process.exit(1);});
