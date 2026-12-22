# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## What this is

Signet is a native macOS Tezos wallet written in SwiftUI. The spec is `docs/spec/SPEC.md` and the
hand-drawn mock of the default screen is `docs/spec/EXAMPLE.png`. Read both before changing the UI.

## Commands

The Xcode project is generated from `project.yml` by XcodeGen (`brew install xcodegen`).
Edit `project.yml`, never the `.xcodeproj` directly, then regenerate:

```sh
xcodegen generate
```

Build, test, and run from the command line (output is noisy; grep for `error:` or `** BUILD`):

```sh
xcodebuild -project Signet.xcodeproj -scheme Signet -destination 'platform=macOS' -derivedDataPath build build
xcodebuild -project Signet.xcodeproj -scheme Signet -destination 'platform=macOS' -derivedDataPath build test
open build/Build/Products/Debug/Signet.app
```

Run a single test (Swift Testing, so filter by suite or suite/test):

```sh
xcodebuild -project Signet.xcodeproj -scheme Signet -destination 'platform=macOS' -derivedDataPath build test -only-testing:SignetTests/AddressTests/shortensLongAddresses
```

Tests use the Swift Testing framework (`import Testing`, `@Test`, `#expect`), not XCTest.
Quit any running Signet first: the app sets `LSMultipleInstancesProhibited`, so the test host
(Signet.app itself) cannot launch while one is open and xcodebuild reports "Could not launch".
Function-level `-only-testing` selection can silently run nothing; select suites.

Live tests are opt-in (S24). Everything tagged `.network` also carries the `.liveNetwork`
condition (`SignetTests/LiveTestTraits.swift`) and is skipped unless the runner sets
`SIGNET_NETWORK_TESTS=1`; `xcodebuild` passes it through as
`TEST_RUNNER_SIGNET_NETWORK_TESTS=1 xcodebuild … test`. The few tests that read the developer's
real `~/.tezos-client` or `~/.signet` state need `TEST_RUNNER_SIGNET_REAL_WALLET_TESTS=1` as
well. Tests that swap the shared bridge's storage or event handler wrap themselves in
`SharedBridge.shared.run { … }` so they never overlap. Under the test host the app itself builds
an in-memory model (`SignetApp.makeModel(isTestHost:)`): no wallet directory, backup, dApp
storage or client is touched (`TestHostIsolationTests`). The bridge has its own offline
regressions in the signet-bridge submodule: `cd TaquitoBridge && npm test` (dApp preparation, dApp identity and grants,
approved limits and injection outcomes).

## Branches

Branching follows `BRANCHES.md`. `main` is the raw development line and `release` is the
current release line (still alpha). Nothing is developed directly on either. Work happens on a
feature branch named `<user>@<feature>`, cut from `main`, where user is `chrispinnock`, `claude`
or `codex` and feature is one word or a short phrase (`claude@offline-signing`). When the
feature is thought done it is merged up into `main`; when `main` is thought ready to ship it is
merged up into `release`, and the version tag goes on `release`. So Claude begins a piece of
work by creating or checking out its `claude@…` branch and commits there; merging into `main`
or `release`, pushing and tagging happen only when asked. `book_preview` and `book_release`
carry the Leanpub book; `transak` holds the widget-based Transak integration that is waiting
for a partner key.

**The dev line (Vienna).** `claude@viennanet-accounts` carries Vienna's stateful accounts
(account upgrade, keyrings, signing with a named key, tza accounts, tz7 keys) and dev
pre-releases are tagged on it (`v0.10.0-dev.N`; a hyphenated tag publishes a pre-release). It
pins signet-bridge's `vienna` line, which bundles a vendored octez.js built from an unpublished
branch with our patches. It was merged into `main` and then taken off again (22 December 2026,
`git revert -m 1 54c41a3`) so that `main` and releases sign through published octez.js only. To
bring `main`'s changes into the dev line, first merge the revert commit with `-s ours` (once,
already done for the first one) and then `main`, or the revert deletes the Vienna code there.
When octez.js publishes Vienna's stateful accounts, the dev line moves to it, the bridge's
`vienna` merges into its `main` without `vendor/`, and here the revert is reverted before the
dev line is merged into `main` (a plain merge would bring back only the later commits).

## Releases

The app version comes from git: `scripts/stamp-version.sh` runs as a post-build phase and writes
`git describe --tags` (minus the `v`) into `CFBundleShortVersionString` and the commit count into
`CFBundleVersion`, so the About panel shows `0.2` on the tag and `0.2-3-g<sha>` afterwards. Tag a
release on `release` before building it (merge `main` up into `release` first; see Branches). Copyright and the About credits live in `Signet/Info.plist` and
`Signet/Resources/Credits.rtf`.

`scripts/release.sh [version]` archives a Release build, signs it with `$DEVELOPER_ID` if set
(ad-hoc otherwise), optionally notarises with `$NOTARY_PROFILE`, and writes `dist/Signet-<version>.zip`
plus `dist/appcast.xml`, the Sparkle feed for that one release (see Updates below), and
`dist/Signet-<version>.dmg` (0.9.7), the stapled app beside an Applications link, signed,
notarised and stapled itself, for people downloading from the release page; Sparkle never
downloads the image, only the zip is given to `generate_appcast`.
Pushing a `v*` tag runs `.github/workflows/release.yml`, which does the same on a macOS runner and
attaches the zip, the disk image and the appcast to a GitHub release; a tag with a hyphen (`v0.10.0-dev.1`) is a **dev release**: built and signed the same way but published as a GitHub pre-release, never marked latest (so Sparkle's feed and existing installs stay on the last real release) and never sent to the Homebrew tap; it may be tagged on a feature branch. Its build number is the branch's commit count, so a dev install is only offered a later real release whose count is higher; signing and notarisation switch on when the repository
secrets described in the workflow exist. Since 0.4.2 those secrets are set, so tagged releases
are Developer ID signed and notarised (identity `Developer ID Application: Christopher Pinnock
(CP8YGC8C4P)`; local builds use `NOTARY_PROFILE=signet-notary`). Setup notes are in
`scratch/APPLEID.md` (git-ignored). The codesign identity is only valid when Apple's Developer
ID G2 intermediate certificate is in the keychain; the workflow imports it, and it had to be
added by hand on the development Mac.

**Homebrew.** `release.sh` also writes `dist/signet-wallet.rb`, a cask pinned to the final zip's
SHA-256 (`scripts/cask.sh <version> [zip]`, the one place the cask is written; never edit it in
the tap). The token is `signet-wallet` because homebrew-cask's `signet` is another app, also
installed as Signet.app. The workflow attaches the cask to the release and, after publication, its
`homebrew` job commits it to the tap `drchrispinnock/homebrew-signet` using the
`HOMEBREW_TAP_KEY` secret (a write deploy key of that repository); without the secret it only
warns. The cask has `auto_updates true`, since Sparkle updates the app, and its `zap` must never
name `~/.signet` or `~/.signet_backups`, which hold keys.

**Updates (Sparkle).** The app updates itself the way iTerm2 and NetNewsWire do: the Sparkle 2
package (`packages:` in `project.yml`) checks `SUFeedURL` from `Info.plist`, which is
`https://github.com/drchrispinnock/signet/releases/latest/download/appcast.xml`, so the feed is
simply the `appcast.xml` asset of the newest GitHub release. `release.sh` makes it with
`generate_appcast` from the resolved package (`build/packages/artifacts/sparkle/Sparkle/bin`):
one item whose enclosure points at the zip on that release's page, release notes embedded from
`dist/Signet-<version>.md` when present (the workflow writes GitHub's generated notes there),
signed with the EdDSA key. The public half is `SUPublicEDKey` in `Info.plist`; the private half
lives in the development Mac's login keychain (made by Sparkle's `generate_keys`) and must also
be the `SPARKLE_PRIVATE_KEY` repository secret (`generate_keys -x file`, then
`gh secret set SPARKLE_PRIVATE_KEY < file`). The workflow requires this secret and a signed appcast before publication; missing signing
material fails the release. Published release assets are immutable: reruns may reuse drafts only. Sparkle verifies the EdDSA
signature and the Developer ID signature of every download. `sparkle:version` is
`CFBundleVersion`, the commit count, so it only ever grows. In the app `UpdaterService`
(`Signet/Services`) wraps `SPUStandardUpdaterController`; "Check for Updates…" sits under the
app menu, and Settings has an Updates section (automatic check, automatic download, last
checked, Check Now). `SUEnableAutomaticChecks` is on so Sparkle skips its first-run prompt;
automatic download is off by default. The updater is not started under the test host.

## Architecture

- **Models** (`Signet/Models`) are plain `Sendable` value types. A `Wallet` is one `Address`
  plus the alias the user gave it, its scheme and public key; the app holds a list of wallets
  and shows one at a time. In the UI these are called **accounts** ("Create account…", "My
  accounts", default alias "My Account"); the code keeps the `Wallet` name. Say "account" in any
  new user-facing text; "wallet" is reserved for the whole key directory and the app itself. `Base58.swift` holds Tezos base58check encoding and the byte prefixes. `AddressScheme` lists every tz prefix
  (tz1 through tz6) with an `isSupported` flag so unsupported schemes stay visible in the type
  system rather than being forgotten.
- **`ChainService`** (`Signet/Services`) is the single protocol for everything read from the
  chain or indexers. `MockChainService` returns the numbers from the sketch; views and previews
  are driven by it until live access lands. New data sources go behind this protocol.
- **Wallet storage is `~/.signet`, in octez-client's format.** `TezosClientStore` reads and writes
  `{public_key_hashs,public_keys,secret_keys}` exactly as octez-client lays them out,
  joining entries by alias, appending only, replacing files atomically and holding `wallet_lock`
  while writing. A shared per-directory in-process lock also serializes threads, since `lockf`
  alone only excludes other processes. Reads take the lock too, and so do recovered backup snapshots (S09); the lock is tried with a
  5 s deadline (`StoreError.locked`), never waited for forever. A change that touches several
  files writes `wallet_journal` first (previous contents of every file, base64) and removes it
  after the last replacement; a journal found by any later read or write means the change was
  cut short and the files are rolled back before anything else happens, so the key files always
  agree with each other. Every file holding secrets or state (`PrivateFile.write`, S10) is
  created `O_CREAT|O_EXCL|O_NOFOLLOW` with mode 0600 before a byte is written, fsynced, renamed
  into place with the directory synced, and reads refuse symlinks; directories we write into
  are hardened to 0700 when we own them and refused otherwise; stale `.<file>.<uuid>.tmp`
  leftovers are swept under the lock. `OctezConnectStorage`, `FileAppStateStore`,
  `FileMultisigProposalStore` and `WalletBackup` use the same primitive. Proposal changes go
  through `MultisigProposalStore.update(_:)`, which merges into what is on disk under the lock,
  and oversized proposals another program wrote are left out (S19). A `Wallet` is therefore an octez alias; `keyKind` records whether its secret is
  unencrypted, encrypted, on a ledger, in AirGap Vault, remote or absent. Clear, encrypted, Ledger,
  AirGap and remote-signer keys can sign (`KeyKind.canSign`). `WalletStore.add(_:locator:)` writes any
  `secret_keys` locator; `add(_:secretKey:)` is the convenience for keys on disk.
  `importWallets(from:)` (S09) first takes the source's own locks and rolls back any journal it
  finds there, copies all three key files as one snapshot, releases that lock and only then takes
  this directory's lock to merge (no nested locks, so opposite imports cannot deadlock); a
  directory cannot be imported into itself (`StoreError.sameDirectory`).
  `secretKey(for:)` and `remove(_:)` take the whole `Wallet` and fail with
  `StoreError.addressMismatch` unless `public_key_hashs` still maps its alias to its address: a
  sheet's `Wallet` can outlive a directory switch, and the alias alone must never pick a key or
  choose what to delete.
  The directory can be changed in Settings; that pointer is the one thing kept in UserDefaults
  (`WalletDirectorySettings`), because it cannot live inside the directory it names. Switching
  rebuilds both stores through the `storeFactory` the app passes to the view model.
  `WalletBackup` copies the wallet files (plus `state`, `contracts` and the multisig proposals)
  into a timestamped generation under `~/.signet_backups` on launch, after key creation/rename
  and on directory change, skipping when unchanged and keeping the newest N (default 10); folder
  and N are `BackupSettings` in UserDefaults and editable in Settings. The files are read as one
  locked snapshot and written into a uniquely named `.<uuid>.partial` staging folder that is
  removed if the job fails. A generation is worth
  writing when any key file, `contracts` or proposals file exists (S28). Each generation carries
  a `.signet-backup` manifest (version, date, source directory, files), and pruning (S05) deletes
  only stamp-named, non-symlink generations directly under the backup folder with a supported,
  complete manifest for the current wallet directory. Unmarked legacy generations, extra
  documents, unknown manifest versions and other wallets' generations are preserved.
  A backup folder that is the wallet directory, inside it or around it is refused
  (`BackupError.overlapsWallet`).
  If `~/.signet` already has keys the app opens on the dashboard. On a cold start (no keys)
  `NoWalletsView` offers its ways in: create a new account (first and highlighted), import an
  existing key or phrase, connect a Ledger, import from a QR code when a camera is attached, or,
  last and only when one exists, import `~/.tezos-client` (an exact file copy). The merge
  path in `TezosClientStore.importWallets` remains but is not exposed in the menu. The app is
  deliberately not sandboxed so it can reach both directories.
- **Keys.** `KeyGenerator` makes tz1 and tz3 keys with CryptoKit and encodes them in Swift, so
  those secrets never enter JavaScript; tz2 and tz4 are generated in the bridge with the same
  `@noble/curves` code Taquito signs with (BLS secrets are little-endian on the wire). New keys
  are written as `unencrypted:` entries, or as octez-format `encrypted:` entries (edesk/spesk/
  p2esk/BLesk: 8-byte salt, PBKDF2-HMAC-SHA512 ×32768, NaCl secretbox, zero nonce) when the user
  sets a password; the bridge's `encryptSecretKey` does the encryption and Taquito's
  `InMemorySigner(key, passphrase)` opens it. Create wallet defaults to encrypted on mainnet and
  clear on testnets and warns that clear keys are unprotected on disk. Send asks for the password
  on the confirm step for encrypted senders; a wrong one surfaces as `ChainError.wrongPassphrase`.
- **`WalletViewModel`** is a `@MainActor @Observable` class owning the wallet list, the
  selected wallet and the loaded balances, domains and NFTs, and `createWallet(alias:scheme:)`.
- **Send.** `SendSheet` + `SendViewModel`: recipient is an address, a `.tez` name (forward lookup via
  `TezosDomainsService.resolve`) or a pick from our wallets/address book; the confirm step shows
  sender → recipient with avatars, the recipient named from our records (verified) or from the
  TzProfiles data TzKT carries in `extras.profile` ("Not verified"), plus fee/allocation/total from
  `estimateTransfer`, which runs in the bridge with a read-only signer so no secret is needed to
  estimate. **The approved estimate is the execution limit (S14).** `TransferEstimate.limits`
  (`OperationLimits`: fee, gas, storage, plus the reveal Taquito will prepend for an unrevealed
  account, priced as it will be sent) travels with the send: `sendTransfer(…limits:)`,
  `performStaking(…limits:)`, `multisigOriginate`/`multisigSubmit` take it and the bridge
  (`src/operations.js`: `prepareApproved`, `checkApproved`, `signAndInject`) prepares the
  operation again with exactly those limits, refuses it if any figure differs or the reveal
  would cost more, forges and signs locally, preapplies and injects; nothing is re-estimated
  after approval. Raw execution refuses increased fee, gas or storage budgets; estimates include
  its storage burn. Multisig uses the same checked preparation and local signing pipeline. A send without limits
  is refused (`SendError.notEstimated`, `WalletError.notEstimated`). **A lost node reply is an
  unknown outcome, not a failure (S15):** the operation hash is computed from the signed bytes
  before injection (`injectSigned`). Signed bytes, source, chain, branch, contents and any originated
  contract address are persisted privately in `~/.signet/pending_operations.json` before the node
  is contacted. Any injection error, including gateway/HTTP errors and mismatched node hashes, returns
  `SentOperation(hash:, injected: false, signedBytes:)`; `SendViewModel` goes to `.unknown`,
  watches the chain (`waitForConfirmation`) and offers "Send the same operation again" (`rebroadcast`, the same
  bytes, so it cannot pay twice). Opening Send restores outstanding work, verifies its locally
  forged intent/hash/source and can resume block scanning or replay identical bytes. Outstanding
  work prevents replacement signing for that account/chain even after an RPC-node change.
  Scan cursors survive restarts; inclusion removes the record. Pre-injection validation failures
  still throw without injection. Multisig, governance, raw and staking paths share this recovery
  boundary; origination confirmation errors retain the computed contract address. Every signing call (`sendTransfer`, `performStaking`, `proofOfPossession`, the dApp
  `octezConnectExecute`/`octezConnectSign`) takes a `SigningKey`: `.secret(key, passphrase:, address:)` or
  `.ledger(LedgerKey, address:)`, serialised by `bridgeSpec` into the JSON the bridge's
  `signerFor` (`src/signers.js`) turns into an `InMemorySigner` or a `LedgerSigner` for the one
  operation. `WalletViewModel.signingKey(for:passphrase:)` builds it from the wallet's kind. Both
  kinds carry the expected address; software `signerFor` requires a nonempty string address
  before loading the key and refuses a key that derives another one
  (`ChainError.keyAddressMismatch` for secrets, `ledgerWrongDevice` for Ledgers).
  **tz4 senders.** An unrevealed tz4 account's reveal carries a BLS proof of possession (the
  key's signature over its own public key) that the node verifies even in simulation, so an
  estimate from a `Wallet` without `proofOfPossession` fails with
  `ChainError.proofOfPossessionRequired` (the bridge's `readOnlySigner` throws it for tz4, and
  takes `{publicKey, proof}` as its key once the proof exists: `TaquitoChainService.
  publicKeyArgument`). `SendViewModel` answers by making the proof through
  `WalletViewModel.proofOfPossession(for:passphrase:)`, keeping it on its copy of the sender and
  estimating again; for an encrypted key the compose step asks for the password first
  (`needsPassphraseForProof`, `SendError.proofNeedsPassphrase`) and keeps it for the confirm
  step. Sending then makes the real proof again with the real signer inside `prepareApproved`,
  the same 96 bytes, so the approved reveal budget holds. The other estimate paths (staking,
  dApps, multisig, bridge, shield) report the typed error for an unrevealed tz4 and do not make
  the proof yet. `BLSSendTests` is the live Shadownet round trip.
  `waitForConfirmation` waits for the operation's block (the bridge's `waitForRawOperation` block watcher, up to 15 blocks; every operation is forged locally, so there is nothing for Taquito to track). `ChainError.fromBridgeMessage` maps the bridge's error
  text (wrong password, Ledger declined / locked / app not open / not connected) to typed errors
  so every sheet words them the same way.
- **Import (0.6).** "Import account…" (burger and Operations menus above Connect Ledger, welcome
  screen, Cmd-Shift-I) opens `ImportAccountSheet` with two tabs, Secret key first (a `SecureField`). *Recovery phrase*: any BIP39
  length (12 to 24 words), optional BIP39 passphrase, curve (ed25519 default, secp256k1, P-256,
  BIP32-Ed25519) and HD path (default `44'/1729'/0'/0'`, account stepper), plus the legacy
  fundraiser derivation (email + password); the address is previewed as you type and the key comes
  from Taquito's `InMemorySigner.fromMnemonic` / `fromFundraiser` in the bridge (`keyFromMnemonic`,
  `keyFromFundraiser`, `validateMnemonic`). *Secret key*: any base58 secret (edsk seed or 64-byte,
  spsk, p2sk, BLsk, mdsk) or an octez-encrypted one (edesk… with its password; stored as is);
  `inspectSecretKey` reports the address and reduces a 64-byte edsk to its seed so it can be
  stored in octez format. Both paths end in `WalletViewModel.importAccount(alias:material:…)`,
  which can encrypt the key for storage like Create account. `KeyImporter` is the protocol
  (`BridgeKeyImporter`, `MockKeyImporter`). **Session-only keys (0.8.3).** The sheet's "Keep the key" choice (in the wallet directory, or only until Signet quits) makes a paper key: `importAccount(…keepForSession: true)` puts it in `SessionKeyStore` (`Signet/Services/SessionKeys.swift`, `mlock`ed bytes wiped on forget) instead of the store, `Wallet.isSessionOnly` marks it, and `WalletViewModel.wallets` is the stored list plus `sessionWallets`. It signs, exports, renames and forgets like a stored key (encrypted in memory too when a password is given) but is never written to the directory or a backup and is gone at quit; the header tags it with an orange "Session only" lozenge. "Remember key…" (both menus, above Forget, shown only while the selected account is session-only: `canRememberSelectedKey`) opens `RememberKeySheet` and `rememberSelectedWallet(storePassphrase:)` moves the key into the directory as it is held, or encrypts a clear one with the password offered there (on by default on mainnet); the session entry is pinned first, removed only if unchanged after the encryption wait, and put back if the store refuses it. `SignetApp.init` sets `RLIMIT_CORE` to 0 so no core dump can carry it. Every entry has an identity and a generation that each change bumps, `add` never replaces a taken alias or address, and Forget pins a `RemovalSnapshot` before the password check and removes only that exact entry afterwards (`remove(matching:)`, S07); `importAccount` rechecks alias and address after its encryption await.
- **Remembered passwords.** Settings > Passwords, "Remember passwords" 0 to 60 minutes
  (`PasswordCacheSettings`, UserDefaults `passwordCacheMinutes`, 0 by default; ignored under
  the test host). `WalletViewModel.signingKey(for:passphrase:)`, which every signing path uses
  (Send, dApps, multisig, staking, bridge, tokens, domains, shielded, Buy's check, proofs of
  possession), remembers a typed password only after a background `keyImporter.decrypt` finds
  it opens the key, and when none is typed uses a remembered one. `PassphraseCache`
  (`Signet/Services/PassphraseCache.swift`) holds each in a `SessionSecret` (locked, wiped)
  keyed by account and tied to a SHA-256 of the encrypted key it opened, so a changed key is
  never handed it; the time runs from when it was typed. It is forgotten on expiry, a change
  of the setting, a wallet directory switch, Forget account, the Mac sleeping, its screens
  sleeping, the session resigning or the screen locking (`SignetApp`), and by "Forget
  remembered passwords". Sheets ask `needsPassphrase(for:)` and show `PasswordField`
  ("Remembered until 14:05", Forget) in place of the field. Export secret key and Forget
  account do not use it and always ask. `PassphraseCacheTests`.
- **Domain expiry reminders.** Settings > Notifications, "Remind me before my Tezos Domains
  names expire" (`DomainReminderSettings`, UserDefaults `domainExpiryReminders`, on by
  default). Reminders are 2 months, 1 month, 2 weeks, 1 week, then 6 to 1 days and the day
  itself. **Nothing is scheduled ahead** (decided 26 November 2026 so Windows and GTK, which
  cannot schedule, behave the same): `SignetApp` checks at launch and every 24 hours while
  running. `WalletViewModel.ownedDomainNamesForReminders` reads mainnet Tezos Domains for every
  account and contract except address book entries (second-level names; `nil`, keep things as
  they are, when a read fails). Then (1) `model.expiringDomains` holds the names within two
  months (`DomainReminders.isDueSoon`) and the dashboard shows `ExpiringDomainsNotice` ("x.tez
  expires in 12 days · owner · Renew", dismissable for the session); (2)
  `DomainReminderService.deliverDue` puts up, **inside the app**, one alert (an `NSAlert` sheet
  on the main window, waiting while any other sheet or alert is attached to it) with the latest
  reminder due for each name that has not been shown (`DomainReminders.plan(...).overdue`), with
  Renew… (app.tezos.domains) and OK; shown ids, which carry the expiry so a renewal starts
  afresh, are kept in UserDefaults `domainExpiryRemindersShown` and recorded once the alert is
  up. No system notification and no permission prompt (decided 27 November 2026); an earlier
  development build's scheduled notifications are removed. "Show a test reminder" puts one up
  for the soonest name. **Porting:** the rules are `DomainReminders` (pure); a port needs the
  shown-ids store, the dashboard notice and an alert in its main window. `DomainRemindersTests`. The Tezos
  Domains API refuses tz5 and tz6 addresses (they cannot own names), so
  `TezosDomainsService.supports` keeps them from ever being asked: they simply have no names.
- **Export (0.6).** "Export secret key…" (both menus, after Rename; enabled for clear and
  encrypted keys only) opens `ExportKeySheet`: a warning, the password for encrypted keys (the
  bridge's `decryptSecretKey` opens them; the clear key is shown and the encrypted form can be
  copied too), then the key masked with a reveal toggle and a Copy button. `WalletViewModel.
  exportSecretKey(passphrase:)` returns `ExportedKey(clear:encrypted:)`; nothing is written anywhere.
  **Recovery sheet.** Once the key is shown, "Recovery Sheet…" prints one page
  (`Signet/Views/RecoverySheet.swift`, after the sketch `docs/spec/recoverysheet.HEIC`): the
  app icon, "Signet Tezos Wallet Recovery Sheet", the alias and date, a QR code of the secret
  key, then the address, public key and secret key in full. The key is printed as it is stored
  (`RecoverySheet.secretKey` is `encrypted ?? clear`), so an encrypted account's sheet carries
  the `edesk…` form and an empty Password box to fill in by hand; a clear key's sheet says it
  has no password instead. The QR code is the bare key, which Scan QR code classifies as a
  secret key and hands to Import account, and octez-client reads too. `RecoverySheetPrinter`
  renders `RecoverySheetPage` with `ImageRenderer` into PDF data in memory (an unhosted
  `NSHostingView` draws a blank page) and prints it through PDFKit's print operation; Signet
  writes no file. A key too long for one QR code (tz5, about 5,300 characters: `hasQRCode` false)
  is printed over several pages instead: the public key as numbered text on the first, then
  the secret key as several codes four to a page (`RecoverySheetCodesPage`, `keyParts`), then
  in full as numbered lines of 90 characters (`RecoverySheetKeyPage`) for when a code cannot
  be read. A part is `signet-key:<index>/<count>:<id>:<chunk>` (`KeyPart` in `QRPayload.swift`,
  680 characters a part, the id the first four bytes of the key's SHA-256; Signet's own
  format). Scan QR code classifies each as `.keyPart`, shows which parts are still missing and
  joins them in any order with `KeyPartCollector`, which accepts the result only when the id
  matches and the joined text is a checksummed secret key; the camera reports every code in
  view and an image or clipboard picture gives all of its codes (`QRCode.decodeAll`).
  `RecoverySheetTests`; set `TEST_RUNNER_SIGNET_RECOVERY_SHEET_OUTPUT=<path>.pdf` to keep the
  rendered page for a look.
- **Forget (0.6).** "Forget account…" (both menus, under Add address) opens `ForgetAccountSheet`:
  one warning for everything, a second one when Signet holds the secret key (clear or encrypted;
  Ledger and watch-only entries get only the first), the password for encrypted keys (checked by
  decrypting), and a note that earlier backups under the backup folder still hold the key.
  `WalletViewModel.forgetSelectedWallet(passphrase:)` captures the store, directory revision and
  `WalletStore.removalSnapshot(for:)` before checking the snapshot's encrypted key. It aborts
  with `WalletError.directoryChanged` after any directory switch, including switching back.
  `WalletStore.remove(_:matching:)` checks the directory identity and a fingerprint of every
  matching account entry under the deletion lock, refusing changed keys or metadata. It drops
  the alias from all three octez files like `octez-client forget address --force`, then the model
  selects the next account and takes a backup of the pruned files.
- **Ledger (0.4).** USB HID is native: `LedgerHID` (IOKit, vendor 0x2c97, usage page 0xFFA0,
  64-byte reports framed by `LedgerFraming`: channel 0x0101, tag 0x05, sequence, length) runs on
  its own run-loop thread, one exchange per device at a time, and answers on the bridge queue.
  The bridge's `NativeLedgerTransport` (`src/ledger.js`) subclasses `@ledgerhq/hw-transport` over
  `__signet.ledgerExchange` / `__signet.ledgerDevices`, and Taquito's `@taquito/ledger-signer`
  does the APDUs (get public key with or without prompt, sign). The Tezos Wallet app on the device
  shows each operation for approval, so the sheets show "Confirm on your Ledger…" while a
  `.ledger` key signs (`LedgerPromptLabel`); exchanges wait up to five minutes. `LedgerKey` is
  octez-client's `ledger://<root id>/<curve>/<path>` (curves ed25519, secp256k1, P-256, bip25519;
  path relative to `44'/1729'`, `h` or `'` for hardened); existing octez ledger aliases load with
  `Wallet.ledgerKey` and just work. "Connect Ledger…" (burger menu, welcome screen, Cmd-Shift-L)
  opens `ConnectLedgerSheet`: polls `LedgerService.devices()` (the real one is
  `BridgeLedgerService`, `MockLedgerService` for tests/previews), checks the app with
  `ledgerAppVersion` (CLA 0x80 INS 0x00; the Baking app is refused), previews the address for
  the chosen curve and account index without a prompt, and on Add derives it again with a prompt
  so the user approves the address on the device before `connectLedger` writes the alias (root id =
  the ed25519 address at `44'/1729'`, as octez names devices, so octez-client can use the entry).
  Before signing, `ledgerSignerFor` checks the connected device derives the wallet's address and
  fails with "does not hold this key" otherwise. Trezor is not supported: Taquito has no Trezor
  signer and Trezor's SDK needs its Bridge daemon and a browser popup.
- **Staking and baking (0.3).** `StakingOperation` (delegate/remove, registerAsBaker, reactivateBaker for a baker the chain deactivated: the same registration again, offered by a Reactivate button in the Baking sheet, stake,
  unstake, finalizeUnstake, updateConsensusKey, updateCompanionKey) is estimated with a read-only
  signer and sent via the bridge's `estimateStakingOperation` / `sendStakingOperation` (Taquito
  `contract.setDelegate/registerDelegate/stake/unstake/finalizeUnstake/updateConsensusKey/
  updateCompanionKey`). `getDelegateInfo` reads the delegate and, for bakers, the delegate record
  (consensus/companion keys, grace period) plus whether the delegate accepts stakers. tz4 keys need a
  BLS proof of possession (`provePossession` via `InMemorySigner.provePossession`) to become
  consensus or companion keys, so only our own tz4 wallets can be chosen for that. **From
  Vienna every consensus and companion key carries a proof** (December 2026, checked live on
  Viennanet: `missing_consensus_key_proof` without one), bound to the chain and the baker:
  `"Tezos consensus key" ‖ chain id ‖ baker ‖ key`, signed by the new key, plainly (Blake2b, no
  watermark) for tz1–tz3 and with the BLS proof-of-possession signature over that message for
  tz4 (the old proof over the bare key is refused there), as `octez-client create consensus key
  proof for <key> and delegate <baker>` makes it. `consensusKeyProofRule` (the node's constants
  carry `tz7_consensus_key_enable` from Vienna: `ConsensusKeyProofRule.everyKey`, else
  `.blsKeysOnly`) decides; the Baking sheet reads it when it opens and then asks for a proof for
  every key, made by `WalletViewModel.consensusKeyProof(by:passphrase:)` (the bridge's
  `src/consensuskey.js`, `consensusKeyProof`, a signing call, software keys only, checked before
  it is returned) when the key is one of our clear or encrypted accounts, pasted otherwise; a
  pasted proof is checked first against the key, the baker and the chain
  (`checkPastedConsensusKeyProof`, the bridge's `verifyConsensusKeyProof`), since the node answers
  a malformed one with a bare "failed to parse the request body" rather than a wrong proof. A
  non-BLS proof goes through the raw path (`TaquitoChainService.needsRawPath`; `rawforge.js`
  forges `ff ‖ length ‖ signature`), since octez.js 25.1 forges BLS proofs only; the node's
  refusals read as `ChainError.consensusKeyProofMissing` / `consensusKeyProofIncorrect`.
  **tz7 (BLS48-581) consensus and companion keys** (Vienna allows them, `tz7_consensus_key_enable`)
  are pasted with their proof, as the baker makes them where the key lives; Signet holds no tz7
  key. The raw path forges `B8pk` (tag 7) and its `B8sig` proof; octez.js cannot verify a tz7
  signature (no pairing), so a pasted proof is checked for its form only
  (`ConsensusKeyProofCheck.unchecked`) and the node checks it in simulation.
  `test/consensus-key.cjs` holds Viennanet's own forging and an applied proof;
  `ViennanetConsensusKeyTests` is the live round trip.
  **Stateful accounts (Vienna, December 2026).** "Upgrade to stateful account…" (both menus,
  after Create proof of possession, shown by `canUpgradeSelectedAccount`: a tz1–tz4 account
  whose key signs messages, on a node whose protocol has the upgrader and not upgraded yet)
  opens `UpgradeAccountSheet`. The account sends 0 tez to the native upgrader
  `KT1UpgradeToStatefuLAccountNow2YZN5k` (`%upgrade`, `Pair rescue_key (Pair proof
  acknowledgment)`; `StatefulAccount`, `Signet/Models/StatefulAccount.swift`) and from then on
  has a keyring, `default` (its own key) and `rescue_key`, whose 32-byte hash the node reports
  (`authenticator_hash`; `accountUpgradeState`, the header's "Stateful" tag). The rescue key is
  an SLH-DSA-SHA2-128s key (`SLsk`/`SLesk`/`SLpk`, a tz6 key hash, `KeyGenerator.
  generateRescueKey`, made in the bridge), stored as octez-client stores one (`gen keys --sig
  slhdsa`): an ordinary alias `<account> (Rescue)` in the key files, encrypted with its own
  password when one is given (on by default on mainnet), written by `storeRescueKey` before it
  signs anything; the dropdown lists such keys under "Rescue keys" with a "Rescue key" tag
  (`Wallet.isRescueKey`). `WalletViewModel+Upgrade.swift`: `prepareAccountUpgrade` reuses an
  earlier attempt's `<alias> (Rescue)` (or the first builds' `<alias>-rescue`) (SLH-DSA is stateless, so that is safe), has the bridge's
  `signAccountUpgrade` (`src/upgrade.js`, a signing call) make the rescue key's proof of
  possession ("Tezos proof of possession" ‖ chain ‖ account ‖ key) and the account's signature
  of the PACK of the upgrader's statement, both checked, then estimates through the
  approved-limits path; `upgradeAccount` sends it bound to its context (S31). Vienna still
  accepts the default key's plain signature from an upgraded account, so every other path
  signs as before (checked live). `test/upgrade.cjs` rebuilds an upgrade Viennanet applied
  (`test/vienna-upgrade.json`), `UpgradeAccountTests` the model on the mock chain, and
  `ViennanetUpgradeTests` is the live round trip.
  **Keyrings and named-key signing.** "Keys…" (both menus, after Upgrade, shown by
  `canManageSelectedKeyring`; `KeyringSheet`) lists the keyring as last read (`knownKeyrings`,
  filled by `checkKeyrings` on every refresh, per network and address) with who holds each key,
  and adds or removes keys (`WalletViewModel+Keyring.swift`). A new key (`Keyring.addableSchemes`:
  ML-DSA-44 first, then SLH-DSA, whose 7,856-byte signatures make what it signs dearer, then
  tz1–tz4) is stored first as
  `<account> (<name>)` (`Keyring.alias`), proves possession for the account (the bridge's
  `keyringProof`, "Tezos proof of possession" ‖ chain ‖ account ‖ key, a signing call) and is
  added by `%add_key`; `%remove_key` never takes `default` or `rescue_key` (the native contract
  would). Every change is a `For_auth` call to the account signed by name (`NamedCall`,
  `estimateNamedCall` / `sendNamedCall`, the bridge's `src/keyring.js`), by `default` when held
  in software, else another software key (`keyringChangeSigner`). The header's "Signs with" menu
  (shown when more than one key can sign) picks which key signs the account's **layer 1**
  operations (`chooseSigningKey`, `AppState.preferredSigningKeys`, per network and address).
  `signingKey(for:passphrase:layer:)` then returns `.stateful(inner, account:, keyName:)`, which
  the bridge turns into octez.js's `StatefulAccountSigner` and `signForged` signs by name;
  `plainSigningKey` is the account's own key and is what messages, proofs, the upgrade and
  layer 2 use (Etherlink knows nothing of keyrings). Layer 1 estimates go through
  `estimating(wallet)`, which presents the signing key's public key, because the approved
  limits are exact and a named ML-DSA signature costs more than an Ed25519 one. Sheets ask for
  the signing key's password (`walletThatSigns`; `PasswordField` names exactly the key it is
  given; `needsOwnPassphrase` for messages and layer 2). Keys held for a keyring are listed in
  the account menu under "Keyring keys" (`keyringKeyHolders`) and tagged "Keyring key". dApp
  operations sign as Send does (`DAppConnectionManager`'s `operationSigner`, priced with
  `dAppAccountKey`, the signing key's public key; the bridge's `octezConnectExecute` signs
  through `signForged`); a tza account is announced to Octez Connect as `walletType`
  `stateful_account` (trilitech/octez.connect#108) with that key and without the `sign` scope,
  tz accounts as `implicit`; not yet tried against a live dApp. The raw path (consensus-key
  updates) refuses a stateful signer for now. **Make Default…**
  (per key in the sheet) replaces the keyring with `%set_keys` (`prepareSetDefault`,
  `Keyring.withDefault`): the chosen key becomes `default`, the old default stays under a name
  ("previous" suggested) or goes, the rest (the rescue key always) stay. Vienna requires
  `default` and `rescue_key` after every change and refuses duplicate names
  (`missing_default_key`), so it cannot be done with `%remove_key`/`%add_key` even in one
  group; and `%set_keys` checks a fresh proof for every key. Proofs are not secret and bound
  to chain, account and key, so Signet keeps every one it makes (`AppState.keyringProofs`,
  "<chain id>|<account>|<key>"; the rescue key's comes from the upgrade) and opens a key only
  when it has none (`KeyringAttemptError.passwordsNeeded`; a key it does not hold is
  `KeyringError.cannotProve`). Once `default` is not the address's key, its plain signature is
  refused (`authenticator_hash_mismatch`) and every layer 1 operation signs by name. Renamed keys
  show their earlier name ("was “laptop”", `AppState.formerKeyNames`, `rememberRenames`). An
  SLH-DSA wallet entry is the rescue key unless a keyring Signet read lists it as a signing key
  (`Wallet.isSLHDSAKey`, `WalletViewModel.isRescueKey`). Live on Viennanet (bridge, scratch
  account): `%set_keys` making a fresh key default and keeping the old as "previous"
  (`oogVPq6o…`), a send by the new default (`ooBLP3Fe…`), and back (`onmpCENDN…`).
  `KeyringTests` (mock); `test/keyring.cjs` rebuilds Viennanet's `add_key` and checks the
  proofs.
  **tza accounts (Vienna).** An account that is a keyring from the start, with no key of its
  own: its address (`tza…`, `Address.isTza`, accepted by `isValidAccount`; no `AddressScheme`)
  is the hash of the native keyring's code hash, the keyring (names and keys, no proofs) and a
  salt of up to 32 bytes, so it is known before it exists. It lives in `contracts`, as
  octez-client's `init tza account` keeps it, and loads as `KeyKind.keyring` (signs, but no
  messages): every operation goes through `keyringSigner` by name. Create account offers a
  "Kind" (Account / Stateful account (tza, post-quantum)) when the node has stateful accounts
  (`networkHasStatefulAccounts`, `statefulNetworks`); `createTzaAccount` (`WalletViewModel+Tza.
  swift`, `makeTzaAccount`) stores `<alias> (default)` (ML-DSA-44) and `<alias> (Rescue)`
  (SLH-DSA), one password for both, draws a salt, has the bridge compute the address
  (`tzaAddress`), keeps the record (`AppState.tzaAccounts`: alias, network, chain id, salt,
  keys) and writes `contracts`, all before any tez move, and selects it. Unfunded, the
  dashboard says "Not funded yet" with Receive and Copy address (the account pays for its own
  creation); funded but not created (`selectedTzaNeedsSetup`: a record whose keyring has not
  been read), `TzaSetupNotice` offers "Set up account…" (`TzaSetupSheet`): `prepareInitTza`
  has each key prove possession for the tza address (kept in `keyringProofs`; an encrypted key
  without its password is `passwordsNeeded`, and the sheet asks for the one password) and
  estimates the `init_account`; `createTza` sends it signed by `default` (the bridge's
  `src/tza.js`, `estimateInitTza` / `sendInitTza`, a signing call, approved limits) and reads
  the keyring. Baking is not offered for a tza account (bakers are key hashes). Balances come
  from the node directly (`staked_balance` answers `null`). "Only show stateful accounts on
  their own network" (`TzaVisibility`, UserDefaults `tzaOnOwnNetworkOnly`, on by default,
  Experimental Features) leaves a recorded tza account out of `wallets` on other networks, and
  the keys of stateful accounts too (`keyringMemberships`: tza records and keyrings read by
  network name, kept proofs by chain id; an account's own key is not a member of it) unless the
  node in use says the key is in use there (`checkMemberKeys`, on every refresh: a balance or a
  revealed key, cached in `memberKeyUse` per network and node; unasked or unanswered stays
  listed). Upgraded tz1–tz4 accounts are always listed. On any network the account menu
  leaves out keys of the wallet's stateful accounts (`foldedKeyIDs`) unless they are in use
  there as accounts of their own or their account is gone; they stay wallet entries (they
  sign), and Keys… has Export… for every key Signet holds (`softwareHolder`). Add address takes a tza address
  (`contracts`, as octez-client keeps it): the user's own account (`.keyring`) when Signet has
  its record or holds a key of the keyring the node reports (`ownsTzaAccount`), else watched
  (`AppState.watchedTza`, shown as `.none`); the sheet lists forgotten tza accounts (records
  outlive Forget, `forgottenTzaRecords`) with Restore. "Print Account Sheet…" (both menus after
  Keys…, `canPrintTzaAccountSheet`; `TzaAccountSheetPage`) prints the address with a QR code,
  network, set-up status, salt and keyring with holders, no secret. In Keys… the rescue key's
  row has Export… (`ExportKeySheet(model:wallet:)`, `exportSecretKey(of:)`) and Replace…
  (`prepareReplaceRescueKey`: a new `<alias> (Rescue n)` stored first, or an unsent attempt's
  reused, then `%set_keys` through `prepareSetKeys`, which Make Default shares). Shielding is
  not offered for a tza account.
  octez.js patch 0004 makes `init_account` Vienna's (`initial_keyring` with proofs, no
  `bls_proofs` or `set_rescue_key`, signed by name with the committed keyring's hash). Live on
  Viennanet: `tzaN71Ws…` (Ed25519 default, `opRLo54x…`, now in octez.js's fixtures and
  `test/tza.cjs`) and, through the bridge, `tzaM2pSj…` (ML-DSA-44 default, `oohzW9nz…`; fee
  0.0148 tez, storage 0.354 tez) then a send by its ML-DSA key (`ooqi8VtJ…`).
  `TzaAccountTests` (mock). "Create consensus key proof…" (both menus after Create proof of
  possession, `canProveConsensusKey`: a tz1–tz4 account whose key Signet holds in software;
  `ConsensusKeyProofSheet`) asks for the baker's address and shows the Vienna proof
  (`consensusKeyProof(by:forBaker:)`) with Copy, as `octez-client create consensus key proof
  for <key> and delegate <baker>`; on a network before Vienna it says so. "Create proof
  of possession…" (both menus, after Export secret key, shown by `canProveSelectedKey`: a tz4
  account with a clear or encrypted key; Taquito's Ledger signer cannot make one) opens
  `ProofOfPossessionSheet`, which asks the password for an encrypted key, calls
  `proofOfPossession(for:passphrase:)` and shows the public key and the `BLsig…` proof with
  Copy buttons, the same proof `octez-client create bls proof for <alias>` prints. The key field
  of the Baking sheet takes a public key or a tz address: an address is resolved by
  `WalletViewModel.publicKey(forKeyOrAddress:)` (shared with the multisig signer picker; our own
  record first, else the key the address revealed on chain, checked locally to hash to that
  address) and the sheet shows where the key came from; an address that revealed nothing, the
  usual case for a fresh signing key, gets an inline note asking for the public key itself
  (`octez-client show address`) and Continue stays off. tz6 (xmpk) keys are only ever pasted. UI:
  `DelegateRowView` under the balances, `StakingSheet` behind the Stake tile, `BakingSheet` from the
  burger menu; `TzKTService.bakers` feeds the baker picker. Staking parameters (`StakingParameters`:
  limit of staking over baking in millionths, edge of baking over staking in billionths) are read
  from `active_staking_parameters`/`pending_staking_parameters` and set with a transaction to self
  on the `set_delegate_parameters` entrypoint. Keys Taquito cannot encode (tz6 `xmpk`) go through
  the bridge's raw path (`prepareRaw`/`sendRawOperation`/`waitForRawOperation`): the node simulates
  and preapplies, but the bytes are forged locally by `src/rawforge.js` (reveal,
  update_consensus_key and update_companion_key only, from octez's `operation_repr.ml`; public
  key tags 0 to 5 for edpk/sppk/p2pk/BLpk/mdpk/xmpk) and the node's forging must match them byte
  for byte or nothing is signed (`verifyRawForging`), so a lying node cannot swap in a transfer.
  `RawForgingTests` checks the encoder against Taquito's `LocalForger` for every key kind it
  knows, and an xmpk against the Quantumnet node's forge helper (network test).
  `TaquitoChainService.rawContents` picks that path. Quantumnet hides the companion-key section (none there; consensus keys may be tz6).
  Baking and Staking sheets are read-only for wallets Signet cannot sign for (watch-only, remote)
  and the wording says so; Ledger wallets operate normally with approval on the device.
- **Buy (0.5, proof of concept).** The on-ramp is a "Provider" dropdown at the top of the Buy
  sheet (`BuyProvider`, remembered in UserDefaults `buyProvider`; Settings has nothing about it):
  Mt Pelerin (default, a widget), Coinbase, Kraken or Transak (0.9.4, no widget: `usesWidget`
  false, `browserPage` the exchange's tez page or Transak's consumer page `transak.com/buy/xtz`).
  Changing the provider resets the sheet to its first step. For a hand-off the sheet shows the
  account address with a copy button and a QR code, the three steps (buy, then
  `deliveryStep`: Withdraw/Send with the address pasted on the Tezos network for an exchange,
  the address given during the purchase for Transak, then wait a block) and an "Open …" button;
  nothing is embedded and no partner agreement or key is needed, which is why they are the US
  options. Every
  widget on-ramp (Transak, Mercuryo, Wert, Meld) needs a partner account under a legal entity
  with the credential on a server, which Signet has neither of; the Transak *widget* (global.
  transak.com with an `apiKey`) sits on the `transak` branch for the day one exists and would
  replace the hand-off case. `BuySheet` shows a widget provider's hosted page inside the app in a
  `WKWebView` (`BuyWebView`: grants camera/microphone to mtpelerin.com only for its identity
  checks, opens `window.open` targets and foreign hosts in the browser; Info.plist carries the
  camera/microphone usage strings), with an "Open in browser" fallback (`MtPelerin.buyURL`:
  `widget.mtpelerin.com`, `type=webview` or `direct-link`, `bdc=XTZ`, `dnet`/`net`
  `tezos_mainnet`, fiat `bsc` from the locale, `addr` pre-filled). When we can sign for the account
  the address is pre-validated: a 4-digit `code`, the Micheline-packed string
  `Tezos Signed Message: MtPelerin-<code>` (`MtPelerin.packedMessage`, 0x05 0x01 length bytes) signed
  with no watermark through the bridge's `signPayload`, and the six-line armored block
  (`MtPelerin.armoredBlock`) passed as `hash`, exactly as Temple does. No activation key is sent
  (`_ctkn`); add `MtPelerin.activationKey` if Mt Pelerin issues one. MoonPay was rejected: Tezos is
  suspended there and address pre-fill needs server-side URL signing. Mt Pelerin does not serve US
  persons; Transak is the fallback if that matters.
- **Governance.** `GovernanceSheet` (burger and Operations menus, "Governance…", shown only when
  `WalletViewModel.canGovern`: the selected account is a baker and we hold a signing key). The
  bridge's `getGovernanceInfo` reads `/votes/{current_period,proposals,current_proposal,listings,
  ballots,ballot_list,total_voting_power,current_quorum,proposal_count/<pkh>}` into
  `GovernanceInfo` (period kind/index/remaining, proposals with voting power, our voting power from
  the listings, tallies, our ballot, upvotes used of 20). In a proposal period the sheet lists
  proposals to tick and upvote and takes a new `P…` hash (`GovernanceOperation.isProposalHash`);
  in exploration/promotion it offers Yay / Nay / Pass; cooldown/adoption, no listing, or an
  already-cast ballot just say so. `sendGovernanceOperation` uses Taquito `contract.proposals` /
  `contract.ballot`; voting operations carry no fee, so there is no estimate step.
  **Etherlink governance (0.9.8).** With Layer 2 on, the Governance sheet gains a Tezos /
  Etherlink picker; the Etherlink tab is Etherlink's kernel-upgrade governance, which lives in
  layer 1 contracts written by Baking Bad (github.com/baking-bad/etherlink-governance), one for
  slow upgrades and one for fast. `Network.etherlinkGovernance` / `defaultEtherlinkGovernance`
  (`[EtherlinkGovernance.Process: Address]`) ship mainnet's Ganesha contracts (slow
  `KT1AXRU3wLc87WNhLhVGrgqDGubLACUMUgPb`, fast `KT19oUVQPnVLuUBYXrBVd46WJnNAMpqkKSwo`; the
  pre-Ganesha ones still answer but count for nothing) and nothing on the testnets; the Networks
  sheet has a "Slow governance" and "Fast governance" field under the Layer 2 node (saved in
  `AppState.etherlinkGovernance` only where they differ, "" for a process turned off), and
  `Network.canGovernEtherlink` is Layer 2 on with at least one contract. The item shows
  (`WalletViewModel.canGovern` / `canGovernEtherlink`) for a baker, or for an account the
  voting-rights contract lists as some baker's voting key. That contract is a Networks
  setting, "Voting rights contract" (`Network.etherlinkVotingContract`, Mainnet
  `KT1Ut6kfrTV9tK967tDYgQPMvy9t578iN7iH`, what both governance contracts name as their
  `delegation_contract`; saved under `AppState.etherlinkGovernance[name]["voting"]`, empty
  meaning the one each governance contract names). `checkEtherlinkVotingKeys` asks the
  bridge's `etherlinkVotingRights` (what the contract's `list_voters(address, Some contract)`
  view answers, read from its `voting_delegations` big map: `votersFrom`) for every signing
  account, beside and apart from the selected account's refresh (a failed balance or history
  read used to hide Governance), once per network, settings and account list
  (`etherlinkVotingKeysContext`), again after any failed lookup; `etherlinkVotingKeys` maps
  account to bakers, `etherlinkVotesFor` is the selected account's. A voting key that is not a
  baker gets the Etherlink tab alone.
  **No views are run**: public nodes such as rpc.tzbeta.net refuse `run_script_view` and
  `pack_data` (401), so `getEtherlinkGovernanceState` (`src/etherlink-governance.js`) computes
  the period from the storage's `config` and the head level exactly as the contract does
  (`periodAt`: `started_at_level`, `period_length`), reads big maps through Taquito with the
  `MichelCodecPacker` (keys packed locally), and takes the rest from the storage: its
  `voting_context` only moves when someone calls an entrypoint, so `deriveState` applies the
  contract's own rule (a context for the same period is current; a Promotion whose context is
  the previous Proposal with a quorate winner takes that `winner_candidate` with nothing voted
  yet; anything else is an empty fresh period). Taquito hands an option of a record over as
  `{ Some: record }` (`unwrapSome`). Our voting power is our listing plus the bakers we vote
  for, as the contract sums it. The proposal list comes from TzKT's big-map listing
  (`proposalsKnown` is false without an indexer, and then only a pasted hash can be upvoted);
  our own upvote count, upvotes and vote are big-map lookups over RPC.
  `EtherlinkGovernance.Operation` is `newProposal(hash)` / `upvote(hash)` (a kernel root hash,
  `0x` and 66 hex digits, 33 bytes, which the contract checks) or `vote(yea|nay|pass)` (the
  contract's spelling; layer 1 ballots say `yay`); the Micheline is built locally
  (`governanceParams`) and sent through the approved-limits path (`estimateEtherlinkGovernance`
  / `sendEtherlinkGovernance`, a signing call), so the confirm step shows the fee.
  `WalletViewModel.estimateEtherlinkGovernance` returns an `EtherlinkGovernanceEstimate` bound
  to the operation, contract and `BridgeContext` (S31) and `performEtherlinkGovernance` refuses
  any other. `EtherlinkGovernanceTests` covers the settings, parsing, menu rule and the mock
  round trip, plus a live mainnet read (`.network`) of the fast contract and a known voting
  key; `test/etherlink-governance.cjs` checks the parameters and `deriveState` offline. Sending
  has not been exercised live: there is no testnet deployment, so the first real vote is the
  check.
- **dApps (Octez Connect / TZIP-10).** The Beacon-fork wallet SDK runs inside the bridge
  (`TaquitoBridge/src/octezconnect.js`) with a `NativeStorage` backed by `OctezConnectStorage`
  (`<wallet dir>/octez-connect.json`) and events pushed to Swift via `__signet.octezConnectEvent`.
  Pairing is Umami-style: the user pastes the dApp's "pair wallet on another device" code
  into **the one dApps sheet** (`DAppsSheet`, "dApps…" in the burger and Operations menus,
  Cmd-Shift-D; December 2026, replacing separate dApps and EVM dApps items). Its single field
  (a `SecureField`, since a code lets its holder pair any wallet with that dApp session) takes
  an Octez Connect code or a WalletConnect `wc:` code, told apart by `DAppCodeKind`, and its
  one list shows both kinds of connection, each tagged Tezos, the Layer 2 (an Octez Connect
  `tezosx-…` grant) or "<Layer 2> EVM" (a WalletConnect session), with Disconnect per row and
  Disconnect all for both. `WalletViewModel.startPairing` (`WalletViewModel+DAppPairing.swift`)
  is the one entry point: it refuses at once what no account could answer (`checkCanPair`:
  an account that signs; for WalletConnect a project id, Layer 2 on and a tz1–tz3 signer;
  `DAppPairingError`), pairs, and sets `dappConnecting`, which the dashboard shows as
  `DAppConnectingNotice` ("Connecting to Teia… its request will open here", or why not) until
  the dApp's first request opens its own sheet, or says so after 90 s
  (`dappFirstRequestWait`). The sheet closes as soon as pairing starts. **A `signet://` link
  opens no sheet** (Chris found the old self-closing sheet confusing): `handleIncomingURL`
  calls `connectDApp`, which pairs in the background and puts any refusal in the dashboard
  notice; Scan QR code's pairing codes go the same way. `pairDAppOverride` is the tests' seam.
  A `signet://?type=tzip10&data=<code>` link opens the app (the `signet` URL scheme is
  registered in Info.plist; `DAppPairingLink.code(from:)` parses it; the app is a single
  `Window` scene and sets `LSMultipleInstancesProhibited`, so a link reuses the running app and
  window instead of opening another). That link shape is exactly what Beacon's / Octez Connect's wallet list opens for
  desktop wallets (`deepLink + "?type=tzip10&data=" + payload`); Signet appears in dApps' lists
  only once a `signet_desktop` entry with `deepLink: "signet://"` is merged upstream. `DAppConnectionManager` parses requests
  (`DAppRequest`), queues them, and `DAppRequestSheet` approves/rejects: permission (pick a wallet),
  operation, sign_payload (`signer.sign`). An operation request is prepared before it can be
  approved (S03): `DAppConnectionManager.prepare` calls the bridge's `octezConnectPrepare`, which
  simulates the batch with a read-only signer (`tk.estimate.batch`) and returns
  `DAppPreparedBatch`: per operation the exact fee and storage burn, the decoded effects for
  standard token calls (`contractEffects`: FA2/FA1.2 `transfer`, `update_operators`, `approve`),
  an `opaque` flag for contract calls it cannot read, the raw parameters, and totals (amount,
  fee, burn, debit) plus a reveal line for unrevealed accounts, and `preparedJSON`, the exact
  operation contents, including the actual reveal, branch, counters and fee/gas/storage limits. The dApp's own `fee`/`gas_limit`/
  `storage_limit` are never used (a higher requested fee is shown as ignored). The sheet shows
  all of it, keeps Approve disabled until preparation succeeds, and `approveOperation(_:prepared:
  passphrase:)` executes `preparedJSON` through `octezConnectExecute`, which refuses any batch
  whose operations lack fee, gas and storage. Execution locally forges those frozen contents,
  verifies the source and reveal key, signs and preapplies them, then injects without rebuilding
  or re-estimating (password for encrypted keys, Ledger approval on the device). After
  injection the manager watches the operation into a block on the chain service (the
  `confirmation` closure `WalletViewModel.makeDApps` passes; the shared bridge, whose
  operation journal the dApp bridge shares), which clears its S15 recovery record; before
  signing, `settlePrevious` waits for any record still open for that account (dApps send
  operations back to back, and the record blocks the next signing) and the sheet says what it
  is waiting for (`awaitingHash`), so the user is never sent to Send to clear it. The watcher
  must not run on the dApp bridge: a read timeout there would discard the Octez Connect
  session. `ShadownetDAppPrepareTests` is the live prepare-then-execute round trip.
  A sign_payload is only accepted
  when its type is `micheline` and the hex is `05` followed by exactly one well-formed Micheline
  expression (`MichelineBinary`, a strict reader of the binary encoding; the bridge's
  `micheline.js` is its twin): the signature is over the raw bytes, so `03…` would be an
  operation signature the dApp could inject. `DAppSignPayload.refusal` rejects anything else
  before it is queued (the dApp gets `SIGNATURE_TYPE_NOT_SUPPORTED`) and the bridge's
  `octezConnectSign` applies the same rule.
  Wrong password or a Ledger that is not ready leaves the request up for a retry. dApp network types map to ours via `DAppRequest.network`, which looks the type up among the identifiers the networks themselves carry: `Network.dappType` (the chain name; `nil` for Custom) and `Network.l2DAppType` for its Layer 2, which is the `dappType` of `layer2`; a network that gains a Layer 2 needs only that identifier (and a Layer 2 node) in `Network.swift`. Octez Connect's `tezosx-<network>` types (`tezosx-mainnet`, `tezosx-shadownet`) are that network's Layer 2 and are served only while the user has Layer 2 on for it: `WalletViewModel.makeDApps` hands the manager the `layer2` networks of the moment (`Network.all` resolved, so the Layer 2 node in use, with the Etherlink chain id pinned; the dApp's `rpcUrl` is not used), and `DAppConnectionManager.network(forType:rpcURL:)` reads them afresh for the sheet, prepare and execute. With Layer 2 off the request is refused with `ConnectError.layer2Off`, and the permission and operation sheets say which network's Layer 2 to turn on in Networks and offer only OK, which refuses the request: there is no Connect or Approve, and `approvePermission` makes no grant for a Layer 2 that is off.
  **Identity and grants (S04, S08).** The bridge forwards nothing the SDK hands it as is:
  `sanitizeIncomingRequest` (pure, tested offline by `test/dapp-identity.cjs`) rebuilds every
  request from authenticated state only: the peer whose session key decrypted the message
  (`context.id`), the sender id derived from that peer's public key, the app metadata the SDK
  stored for that sender at permission time and the wallet's current permissions (every grant the sender holds for the account is tried, since a dApp can be connected on a network and on its Layer 2 at once). A message
  whose own `senderId` or `appMetadata.senderId` claims another sender is refused outright (the
  SDK records grants under the id the message claims, so correcting it would be unsafe);
  branding comes from the pairing record or the stored grant, never from the request; only
  allow-listed fields survive. Operation and sign requests need a stored grant for that exact
  sender, account and scope (and, for operations, the same network type and custom endpoint),
  else `NOT_GRANTED_ERROR`. Swift takes the sender id from the message's own field (the one
  the bridge set), never from `appMetadata`, and `DAppConnectionManager.grant(for:)` checks the
  grant again, freshly read, right before signing. Revoking a grant (`disconnect`, the bridge's
  `octezConnectDisconnect`) refuses the queued requests it covered, and when it was the dApp's
  last grant it ends the session **and tells the dApp**: Octez Connect's disconnect message is
  sent before the peer is dropped (the SDK's own `removePeer(peer, true)` drops first; many
  wallets send nothing, which leaves the dApp showing an account that no longer answers, as
  Devon pointed out). An undelivered message still drops the peer; Disconnect all tells every
  peer first (`test/dapp-disconnect.cjs`). Live, 10 December 2026: TezInvaders paired from its
  browser link without a sheet and showed itself disconnected when Signet disconnected it. A disconnect the dApp sends is handled by the SDK,
  which drops the peer and its grants; a wallet directory change stops the old client (aborting its
  queue) and builds a new manager on the new directory's storage (`dappStorageFactory`), so
  sessions never cross directories. **Budgets (S19):** `REQUEST_LIMITS` in the bridge (message
  256 KB, 64 operations, id/text/URL lengths, 64 KB sign payload, 4 pending requests per peer)
  are enforced before anything is queued; Swift keeps at most 16 pending requests;
  the SDK serializer checks serialized size/depth before parsing, and native HTTP replies have
  byte/string/depth/node budgets before SDK parsing/decryption. Foreground bridge calls are
  serialized and bounded; read/preparation timeout or cancellation tears down the context and
  its HTTP/timers, while signing/injection and Ledger sessions retain their outcome boundary.
  Stale callbacks cannot enter a new context. Replies are capped at 32 MB (`maxResponseBytes`). **Replies (S17):** a
  completed request whose reply the relay did not take is kept in `undelivered` with its
  response; the sheet offers "Send reply again" or Dismiss and never signs or injects a second
  time (`redeliver`). **Startup (S18):** the bridge publishes the client only after `connect()`
  succeeds and shares one in-flight start (`starting`); starts await full stop/disconnection.
  Swift shares start/stop tasks, and each directory manager owns a separate bridge/client/storage;
  invalidation is synchronous at directory replacement and failed grant lookups deny signing;
  pairing returns at once and reports `paired` / `error` events (`DAppConnectionManager.pairing`).
  **Endpoints (S12):** a dApp's custom RPC must be public HTTPS without credentials
  (`EndpointPolicy`), or exactly one of our networks' default endpoints (scheme, host, port and
  path and query; `DAppRequest.sameEndpoint`); the sheet shows the endpoint for custom networks.
- **Multisig (0.8).** Octez-client's generic multisig, driven through Taquito. Menu section
  (burger and Operations, after dApps): Create multisig, Add multisig, Sign multisig
  transaction, Submit multisig transaction. Contract aliases are octez-client's `contracts` file in
  the wallet directory (`TezosClientStore.loadContracts`/`addContract`), so `octez-client` can use
  the same names, and `load()` joins them into the wallet list as watch-only KT1 entries: a
  created or added multisig appears in the account dropdown under "Contracts" (tagged
  "Contract") and is selected, with its balance (the bridge reads a KT1's `balance`, since the
  node refuses `full_balance` for contracts) and its delegate row. `WalletViewModel.
  multisigContracts` is derived from `wallets`. Aliases are unique across `contracts` and the
  three key files; rename and Forget work on contract aliases too. A KT1 given to Add address
  also goes to `contracts`: octez-client refuses to read a `public_key_hashs` holding one. The
  faucet button and prompt are off for contracts (faucets fund implicit accounts only).
  Proposals awaiting signatures are `multisig-proposals.json` beside it
  (`FileMultisigProposalStore`); both are backed up. The bridge (`src/multisig.js`) embeds the
  script from octez's `client_proto_multisig.ml` as JSON (`src/multisig-script.json`, made with
  `octez-client convert script … from michelson to json`); its `Script_expr_hash`
  `exprub9UzpxmhedNQnsv1J1DazWGJnj1dLhtG1fxkUoWSdFLBGLqJ4` is what octez-client recognises, and
  `multisigInfo` computes the hash of any contract's code to decide whether it is a multisig
  (legacy multisig scripts are refused). A proposal carries a `MultisigAction`: a transfer, or
  `setDelegate` (a baker, or `nil` to withdraw). A transfer is a lambda built exactly as octez's
  `managed_contract.ml` writes it (bytes literals, `ASSERT_SOME` expanded); a delegate change is
  `client_proto_multisig.ml`'s `Change_delegate` lambda (`DROP; NIL operation; PUSH key_hash
  <bytes>; SOME; SET_DELEGATE; CONS`, or `NONE key_hash` to withdraw). `MultisigScriptTests`
  checks all three against bytes `octez-client prepare multisig transaction … --bytes-only`
  printed. Every signer signs
  `pack (Pair (Pair chain_id contract) (Pair counter (Left lambda)))` with no watermark, so
  signatures from Signet and `octez-client sign multisig transaction` combine; `multisigSubmit`
  places each signature in its key's slot by verification (any order), calls `main` with
  `(Pair (Pair counter (Left lambda)) sigs)` and refuses when the counter moved. `MultisigService`
  (`BridgeMultisigService`, `MockMultisigService`); `WalletViewModel` has `createMultisig` (an optional initial balance, `amount`, is moved in by the origination itself: the bridge passes it as `balance` with `mutez: true`, so the estimate's limits cover it; the sheet's "Initial balance" field defaults to 0),
  `multisigSignerKey(from:)` (a signer given as a public key, one of our accounts, an address-book
  entry or a pasted tz address; addresses resolve to the key they revealed on chain via
  `multisigRevealedKey`, else `MultisigError.notRevealed`; the node is not trusted to say whose
  key it is: the bridge and the model both derive the key's address locally and refuse one that
  does not hash to the address asked for, S29, `MultisigError.keyAddressMismatch`),
  `addMultisig` (must be generic and one of our keys among its signers), `proposeMultisig(_:from:)`
  (`proposeMultisigTransfer` is the transfer shorthand; `signMultisigProposal` treats the
  proposal file as untrusted, S27: it re-prepares the action against the chain and requires the
  same chain id, counter, keys, threshold and bytes, then signs through the bridge's
  `multisigSign`, which builds the packed payload itself from chain/contract/counter/action and
  never accepts bytes, and the bytes it returns must equal the stored ones; the directory
  revision is rechecked after the password wait; the Sign sheet has an action picker,
  Transfer / Set delegate / Remove delegate, and opens on `signMultisigPreset` when the delegate
  row of a selected contract is clicked),
  `signMultisigProposal`, `addMultisigSignature`, `submitMultisig`. `ShadownetMultisigTests` is the
  live 2-of-3 round trip (a transfer, then a delegate change) and checks local packing against
  the node's `pack_data`.
- **Scan QR code.** "Scan QR code…" (both menus, after Connect Ledger) and the welcome screen's
  "Import from QR code" show only while `WalletViewModel.hasCamera` is true; `CameraWatcher`
  (`Signet/Services/QRScanner.swift`, made by `SignetApp`, never under the test host) sets it
  from an AVFoundation discovery session (built-in, external and Continuity cameras) and the
  connect/disconnect notifications. `ScanQRSheet` shows the camera (`QRCaptureSession`: frames
  to Vision's barcode request on a private queue, each distinct code yielded on an
  `AsyncStream`; nothing is recorded or logged, since a code may be a secret key), a camera
  picker when there are several, and "Paste from Clipboard" (Cmd-V: a QR code in a clipboard
  image such as a screenshot, else the clipboard's text, `QRCamera.textFromPasteboard`) and
  "Choose Image…", because a camera cannot see a code on this Mac's own screen.
  `QRPayload.classify` (`Signet/Models/QRPayload.swift`, pure) decides by shape and base58
  checksum what the text is: a pairing code (any `…?type=tzip10&data=…` link,
  `DAppPairingLink.code(fromScanned:)`, or bare base58check over JSON), an address (also as a
  `tezos:` URI), a public key, a secret key (clear or octez-encrypted) or a recovery phrase by
  shape. The scan sheet acts on nothing itself: it sets `pendingScan` (`ScanHandoff`) and
  dismisses, and its `onDismiss` calls `routePendingScan`, which pairs a dApp code at once
  (`connectDApp`, as a browser link does), opens Import account on `importPrefill` (the key in its `SecureField` or the
  phrase tab, so alias, encryption and session-only are still chosen there), Add address on
  `addAddressPrefill` or Send on `sendPrefill`; each sheet clears its prefill when it appears.
  An address (or a public key, hashed locally by `address(forScannedPublicKey:)`) is shown in
  the scan sheet first with Add to Address Book… and, when `canSendFromSelected`, Send…; it is
  the only scanned content ever displayed. A pairing code is refused until an account that can
  sign exists. The camera needs `com.apple.security.device.camera` in `Signet.entitlements`
  (hardened runtime) and `NSCameraUseContinuityCameraDeviceType` in `Info.plist`.
  `QRScanTests` covers classification, the clipboard and the routing; the camera itself can
  only be checked by hand.
  **AirGap Vault.** Vault's "Pair Account" code (QR Code V3) is an AirGap IAC message:
  `gzip(CBOR([3, [[1, type, protocol, id, payload]]]))` (`Signet/Models/AirGap.swift`; the
  payload is the message type's JSON schema as an array of its properties in alphabetical
  order, hex-looking strings as bytes behind a one-byte tag) carried as a Blockchain Commons
  Uniform Resource, `ur:bytes/…` in Bytewords, or `ur:bytes/n-m/…` frames of an animated code
  whose frames after the first m are fountain-coded mixes
  (`Signet/Models/UniformResource.swift`: Bytewords, CRC-32, a bounded CBOR reader/writer,
  Xoshiro256**, the alias sampler and the decoder, matched to `@ngraveio/bc-ur`). Scan QR code
  classifies frames as `.uniformResource`, gathers them in `UniformResource.Decoder` (any
  order, mixed frames included; the sheet shows progress) and hands the Tezos account shares
  (`AirGap.accounts`, protocol `xtz`, ed25519, hex public key) to `AddAirGapAccountSheet`
  through `ScanHandoff.airGap`. `WalletViewModel.addAirGapAccount` derives the address from
  the public key and writes an octez alias whose `secret_keys` locator is
  `airgap://<master fingerprint>/<path>` (`KeyKind.airgap`; octez-client lists it as "airgap
  sk known" and leaves it alone); the header tags it "AirGap". `airgap-…://?ur=` links are read
  too; the old `?d=` format (`.airGapLegacy`) gets a note to pick QR Code V3. **Signing.**
  `KeyKind.airgap.canSign` is true and `SigningKey.airgap(publicKey:address:)` goes to the
  bridge as `{kind: "airgap", publicKey, address}`; `src/airgap.js`'s signer accepts only the
  operation watermark (0x03), hands the forged hex to Swift through `__signet.airgapSign`
  (no deadline, like every signing call) and checks the returned signature with
  `verifySignature` against the account's `edpk` before Taquito uses it (`test/airgap.cjs`).
  Swift's `AirGapSigning.shared` (`Signet/Services/AirGapSigning.swift`) opens one panel at a
  time as an AppKit sheet on the deepest sheet of the front window, so every sheet that signs
  works unchanged: it shows the type 5 request (`AirGap.signRequest`, `callbackURL`
  `airgap-wallet://?d=` which Vault requires; `UniformResource.encode` at 200 bytes a frame,
  pure frames cycled every 250 ms), then scans the Vault's type 6 reply with the camera or a
  pasted screenshot (`AirGapSignSession`), and `AirGap.signature(in:id:forged:)` takes the
  signature only from a reply to that id carrying exactly the bytes sent. Messages cannot be
  signed with the Vault (`KeyKind.signsMessages` is false: dApp sign_payload, multisig
  proposals, Mt Pelerin's check); multisig submission and dApp operations can. The Vault's old
  Tezos code decodes the operation to show it, so a newer encoding (a reveal) may not display.
  **Remote signers** (anything speaking octez-signer's protocol: octez-signer, Signatory,
  Russignol; user-facing text names none of them as *the* signer). "Connect Remote Signer…" (both menus after Connect Ledger,
  and the welcome screen) opens `ConnectRemoteSignerSheet`: HTTP, HTTPS or TCP with
  octez-signer's default ports (6732, 443, 7732; `RemoteSignerLocator.Transport.defaultPort`,
  any port may be typed), host, the key's address (or "List Keys", `known_keys`, which
  octez-signer 21 and earlier do not answer), and a name. `WalletViewModel.checkRemoteSigner`
  asks the signer for the key's public key and derives the address from it locally (a key for
  another address is `RemoteSignerError.keyMismatch`), and reports a signer started with
  `--require-authentication`, which Signet cannot authenticate to yet; `connectRemoteSigner`
  checks again and writes octez-client's locator (`tcp://host:port/tz1…`,
  `http(s)://host:port[/path]/tz1…`, `unix:/path?pkh=…` read too) in both `secret_keys` and
  `public_keys`. Plain HTTP is only for local or private hosts (`EndpointPolicy`, plus
  `NSAllowsLocalNetworking`); TCP may go anywhere with a note that it is unencrypted.
  `KeyKind.remote` signs operations and messages; `remote:tz1…` (a signer configured in
  octez-client) is `.unknown`. `SigningKey.remote(locator, publicKey:)` goes to the bridge's
  `src/remote.js` signer, which asks Swift through `__signet.remoteSign` (watermark in front of
  the bytes), puts the reply in the key's form (base58, often generic `sig…`, over HTTP; raw
  bytes over a socket; BLS/ML-DSA get the `ff03`/`ff04` operation marker) and uses it only
  when `verifySignature` accepts it for the account's key (`test/remote-signer.cjs`); tz4
  proofs of possession come from `bls_prove_possession` and are verified too. Swift's
  `NetworkRemoteSignerService` (`Signet/Services/RemoteSignerClient.swift`) speaks the JSON RPC
  over URLSession with `BoundedHTTP`, and the binary protocol (`SignerWire` in
  `Signet/Models/RemoteSigner.swift`, from octez's `signer_messages.ml`: 2-byte length frames,
  one-byte request kind, `00`/`01` result tag, an absent trailing optional field written as
  nothing, lists behind a 4-byte length inside unions) over Network.framework, asking for
  `authorized_keys` and signing on one connection as octez-client does, with a 120 s deadline.
  A tz4 sign request names the key with its signature version (`03 ‖ pkh ‖ 03`). tz4 needs
  octez-signer 23 or later: Octez 23 moved BLS signing from the augmented scheme to the
  proof-of-possession one the chain checks, so an older signer's tz4 signature fails the
  bridge's check (and over TCP it cannot read the request and closes), both reported as such.
  `RemoteSignerTests` uses bytes captured between octez-client and octez-signer 21. A refusal
  (`RemoteSignerError.declined`) names the signer, the request and the key with the signer's
  own reason, which octez writes as a BSON document in the error trace (`SignerWire.errorReason`).
  `AirGapTests` uses vectors made with
  `@airgap/serializer` 0.14.0 and `@ngraveio/bc-ur` 1.1.13.
- **Experimental features.** Settings has an "Experimental Features" section. **Layer 2
  branding** (`Layer2Branding`, UserDefaults `layer2Branding`, Etherlink by default): with
  Tezos X chosen, every user-facing "Etherlink" reads "Tezos X" and the Etherlink logo becomes
  `TezosXLogo` (the Tezos coin with a yellow X at its top right). User-facing text says
  `\(Brand.l2)` and images use `Brand.l2Logo`, never the literal name or `EtherlinkLogo`;
  `Network.l2Name` follows the setting for Etherlink and keeps a rollup's own name (Previewnet).
  Code names, contracts, URLs and chain data stay Etherlink's. Changing it redraws the
  dashboard and refreshes (`WalletHomeView`); open sheets pick it up when reopened. The test
  host shares the app's UserDefaults, so under it the stored branding is ignored.
  `Layer2BrandingTests`. **Consolidated balances** (`ConsolidatedBalances`, UserDefaults
  `consolidatedBalances`, off by default): the dashboard's tez, Layer 2 and Shielded rows
  become one tez row (`AssetBalance.consolidated`, applied in `AssetListView`) whose amount
  is all of them and whose breakdown is spendable, staked, unstaking, then a line per folded
  row; an unreadable row adds nothing and its line says "unavailable". Tokens are untouched.
  `ConsolidatedBalancesTests`. **Layer marks** (`LayerMarks`, UserDefaults `layerMarks`, "tz"
  by default): how the Activity, Assets, NFTs and Domains tabs mark a layer, in `LayerToggles`
  and in `EtherlinkMark` on layer 2 rows and tiles: the small logos (Tezos X uses
  `TezosXMini`, `Layer2Branding.miniLogo`, the coin with a much bigger yellow X and a smaller
  ꜩ, since the full logo is hard to tell from the Tezos coin at 16 points), or the text L1 /
  L2 (an accent-coloured L2 capsule on rows and tiles).
  **Show EVM address** (`ShowEVMAddress`, UserDefaults `showEVMAddress`, off by default,
  ignored under the test host): the header shows the account's EVM address (EIP-55, shortened
  and set like the Tezos address, with a copy button) under its Tezos address, only once
  `WalletViewModel.linkedEVMAddress` says the alias is linked on the network's Etherlink
  (`refreshLinkedEVMAddress`, run with every refresh and when the setting changes); an
  unlinked alias is never shown, since tez sent to it would be stuck.
- **Appearance.** `Appearance` (OS / Light / Dark) lives in UserDefaults and is applied app-wide via
  `NSApp.appearance` by the `appliesStoredAppearance()` modifier on the root views.
- **Menus.** The burger menu (`AppMenuButton`) and the menu-bar "Operations" menu in `SignetApp`
  share one item list, `OperationsMenuItems` in `WalletHeaderView.swift` (Create account, Import account, Connect Ledger, Scan QR code when a camera is attached, Rename account, Export secret key, Create proof of possession when the account is a tz4 whose key we hold | Add address, Remember key when session-only, Forget account |
  dApps, Bridge when applicable, Move assets | Shield tez, Unshield tez, Send shielded, Shielded address when shielding is on | Create multisig, Add multisig, Sign multisig transaction, Submit multisig
  transaction | Baking, Governance when applicable | Networks, Shielded settings, Settings, Refresh); only the Settings shortcut differs, since the app menu already
  has Cmd-comma. File has Create Backup (`backUp(force: true)`). Help has Getting Started and Signet Website (`websiteURL`,
  https://signetwallet.org) in place of the default help item (`HelpMenuItems`). Getting Started
  opens a window of its own (`GettingStartedView`, a `Window` scene) showing the book's chapter
  a copy of `110-starting.md` with the screenshots it shows (`110/`, plus `120/networks.png`) in
  `Signet/Resources/GettingStarted`, bundled as resources by `project.yml` (the book's manuscript
  is no longer in this repository), rendered by `Markua` (`Signet/Models/Markua.swift`: the subset of
  Leanpub's Markua the book uses; `<!-- -->` author notes dropped; everything escaped; pictures
  only from beside the chapter) in a web view with JavaScript off; links within the chapter
  scroll, other chapters go to Leanpub (`Markua.bookURL`), other links open in the browser.
  Re-copying the chapter (and any new pictures it shows) into that folder is all an update needs; `GettingStartedTests` checks every picture it
  shows is in the bundle.
- **Disclaimer.** `showsLaunchDisclaimer()` (`DisclaimerAlert.swift`) puts up the "very new
  software" alert (OK / Exit) when the main window appears; the `showsDisclaimer` UserDefault,
  toggled in Settings under Appearance, turns it off. Suppressed under the test host.
- **Node status.** `NodeMonitor` polls `/chains/main/blocks/head/header` every 30 s and
  classifies the reply (green fresh head, yellow stale/slow/HTTP error/odd payload, red no
  connection); `NodeStatusBar` pins it to the bottom of the window (light and host only while healthy; the
  level, head age and latency are in the tooltip, and problems are written out); while the network has Layer 2 on a
  second line beneath it shows the Layer 2 Michelson node (`WalletViewModel.l2Monitor`, a
  `NodeMonitor` with `layer: .two`, idle and grey when there is no Layer 2 node), and a header
  naming another chain than the pinned one is red. `evaluate` is pure for tests.
  **Chain identity (S12).** Long-lived networks pin `Network.expectedChainID` (mainnet
  `NetXdQprcVkpaWU`, Shadownet `NetXsqzbfFenSTS`, Bakingnet `NetXvNVUNbWHxGt`, Ushuaianet
  `NetXpX8WSZkAZZA`, Viennanet `NetXXGRzjzGYBK5`; Weeklynet, Quantumnet and Custom pin nothing); before any estimate or signing
  `TaquitoChainService.verifyChain` and the dApp prepare/execute calls ask the node for
  `/chains/main/chain_id` through the bridge's `assertChain` and refuse a node serving another
  chain. The Networks sheet asks a newly typed node (layer 1 or Layer 2) the same question
  before Apply adopts it (`WalletViewModel.checkNode` → `NodeMonitor.identity`, a `NodeIdentity`:
  `unpinned`, `matches`, `mismatch`, `unchecked`): a node on another chain, or one that cannot be
  asked, is warned about in orange under the field with a Use Anyway button instead of being
  applied; unpinned networks are not asked. The Networks node field (`Network.nodeURL(from:)`) takes `https` anywhere, plain `http`
  only for this machine or the local network, and refuses credentials and other schemes
  (`nodeURLProblem` words the refusal). `EndpointPolicy` (`Signet/Services`) is the one place
  that decides what counts as local or private (loopback, link-local, RFC 1918, CGNAT, ULA,
  `.local`, bare names) and can resolve a host to check it.
- **Balances.** The node's `balance` is only the spendable part. `TezBalance` carries spendable,
  staked, unstaked-frozen and unstaked-finalizable tez; the tez row shows the total (the node's
  `full_balance`) and expands into those lines. Fetched via Taquito's RPC client for tz1 to tz4
  and by direct RPC for tz5/tz6. The node refuses `full_balance` with a 500 "missing_key" storage
  error for an account it has never seen; both paths map that to `ChainError.accountNotOnChain`,
  which the dashboard shows as "Key not found on chain" in place of the balance rows, with a
  "Get test tez" button on testnets and a Receive/buy prompt on mainnet. `FaucetService` speaks the
  teztnets faucet API directly (`/info`, `/challenge`, SHA-256 proof-of-work, `/verify`, as the
  `get-tez` CLI does, no captcha, with strict challenge validation, a bounded, cancellable
  solver and capped rounds, S21); `WalletViewModel.requestTestTez` drives it and polls until the
  account appears. Faucet URLs are `Network.faucetURL` from teztnets.json. `refresh()` fans out all loads concurrently.
  **Native HTTP (S19).** Every `URLSession` read outside the bridge (node RPC in
  `TaquitoChainService`, TzKT, the node monitor's probe, the faucet, Tezos Domains) goes through
  `BoundedHTTP.data(for:session:limit:json:)` (`Signet/Services/BoundedHTTP.swift`): the body is
  collected by a task-local delegate that rejects oversized headers/chunks and explicitly
  cancels the underlying request on rejection or caller cancellation. A
  JSON body must also fit `JSONBudget` depth/node/string limits (`.small`, `.record`, `.page`)
  before it is parsed; page readers also cut rows to the requested limit. Caps are per purpose
  (16 KB for a balance or chain id, 256 KB for an account record, 4 MB for a page).
- **Views** map one-to-one onto the sketch: `WalletHomeView` composes `WalletHeaderView`
  (the alias is a dropdown that switches wallets; shortened address with copy button; Tezos
  Domains name stacked beneath the address, a round `AccountAvatarView` on the left fed by TzKT's
  avatar service `services.tzkt.io/v1/avatars/<address>` (TzProfiles or known-account logo, else
  an identicon; WebP, decoded by ImageIO) via `Profiles.avatarURL(for:)`; avatars and TzProfiles names always come from mainnet
  services whatever network is selected, because a TzProfile is a mainnet identity), fetched live from the Tezos Domains GraphQL API by
  `TezosDomainsService` and omitted when the address has no reverse record; a hamburger menu
  reserved for other actions, not wallet switching),
  `ActionButtonsView` (Send, Receive, Buy/Get, Stake; Receive opens `ReceiveSheet` with a Core Image QR
  code of the address, and with Layer 2 on (and `EtherlinkAlias.isOffered`, on since the Etherlink 8.0 alias went in) the logo at its top left is a menu that switches to
  the account's address on Etherlink's EVM side, `EtherlinkAlias.address(for:)`: the first 20
  bytes of Keccak-256 over the base58 address string, as the EVM node's
  `tez_getTezosEthereumAddress` answers, computed by `Keccak.swift` since CryptoKit has none; on testnets Buy becomes Get and opens `FaucetSheet`, which drives
  `WalletViewModel.requestTestTez(amount:)`; on Mainnet Buy opens `BuySheet`. Sell was dropped for good: it would mean handling bank accounts), `AssetListView` (tez, then Etherlink, then
  other tokens) and `ActivityTabsView`, a segmented bottom section (Activity, Assets, NFTs, Domains; `WalletViewModel.ActivityTab`). The Domains tab (`DomainListView`) lists the Tezos Domains names the account owns or that point at it, the published reverse record first, with owner, target and expiry (orange under 30 days, red once expired), read when the tab is shown (`loadDomainList`, `TezosDomainsService.domains(of:)`: the API answers at most 50 names a request, so owned and pointing names are paged with its `after` cursors, up to 10 pages; `ChainService.tezosDomains`, `nil` off mainnet) and kept per account and network (`domainListKey`). The tab is offered only where Tezos Domains exists (`activityTabs`, `shownActivityTab`), i.e. Mainnet. Activity is `TransactionListView` (last 25
  operations from TzKT `/v1/accounts/{address}/operations`, parsed by `TzKTService.parseOperations`
  into `TezosTransaction`; with Layer 2 on, Etherlink's operations for the account are read the same way from Etherlink's TzKT through `layer2Chain` and merged in newest first (`WalletViewModel.mergedHistory`), each tagged `layer` 2 (`onLayer2`, id prefixed `l2:`) and shown with a small Etherlink logo beside the amount, its tooltip and explorer link being Etherlink's; while Layer 2 is on, two logo toggles right of the activity picker (`LayerToggles`, Tezos and Etherlink, both on by default, `shownLayers`) cut all three tabs to the chosen layers (`visibleTransactions` / `visibleTokens` / `visibleNFTs`, `layerEmptyText` wording an empty tab); the Assets and NFTs tabs likewise take Etherlink's token listing through `layer2Chain` (`etherlinkPortfolio`, `Portfolio.onLayer2` / `adding`; tokens and NFTs carry `layer`, id prefixed `l2:`, and show the `EtherlinkMark`), though as of October 2026 Etherlink's TzKT indexes no Michelson-side tokens at all; an internal operation a contract made because we called it, such as a multisig payout (sender the contract, `initiator` us), is outgoing with `via` the contract, not money coming in from it; rows show the counterparty's avatar and name, our alias with a green seal
  when it is one of ours, else TzKT's alias, via `WalletViewModel.displayName`), `TokenListView`
  (the Assets tab: fungible/DeFi tokens from the same TzKT `/v1/tokens/balances` call via
  `TzKTService.fungibleTokens`: anything with decimal places or FA1.2, amount divided by the
  decimals, logo from thumbnailUri/icon, kept in `WalletViewModel.tokens`, not in the top balance
  list; **metadata fallback (0.9.11):** a balance row TzKT reports with `metadata` null (an indexer without a metadata resolver, such as Etherlink's TzKT, or a very fresh mint) is filled by `TokenMetadataResolver` before classification: the contract's `token_metadata` big map entry is read through the same indexer (`TzKTService.tokenInfo`, hex-decoded `token_info`), its `""` URI is fetched from the IPFS gateways or a public HTTPS address through `PublicHTTPClient` with a 256 KB cap and a JSON budget (`tezos-storage:` is not followed), direct `token_info` entries override the document, at most 12 rows are resolved per load and hits and misses are cached in `TokenMetadataCache` for the process; `Metadata` decodes leniently, with `decimals` a number or a string) and `NFTGridView` (a scrolling grid fed by `TzKTService`: tokens with zero
  decimals that name any artwork (a token whose artwork Signet cannot show, such as an HTML
  artifact, is listed with a placeholder tile rather than dropped, so it can still be seen,
  transferred and moved), newest first by the balance row's `lastTime` across both layers (`Portfolio.newestFirst`), a video or sound artifact (`NFT.isMoving`, from the artifact's format) wearing a play badge since its tile is only a still, `ipfs://` expanded to one URL per gateway by `IPFS.candidateURLs` and loaded by `ImageLoader`; an inline image (`data:image/…`, base64, percent-encoded or raw SVG; `DataURI`, image types only, 8 MB decoded) is its own single candidate in canonical base64 form and is decoded in place with no request and no disk cache, as fully on-chain NFTs need (first seen on Quantumnet, BORING FACTORY's pixels held by `tz5iYZf1…`, whose `token_info` carries the SVG; `TzKTService.tokenInfo` allows 4 MB for that); Download saves it as is and View Artwork is not offered for it; which tries them in order and downsamples (ipfs.io rate-limits, Filebase is fast); `TzKTService.bestImageURLs` lists displayUri first, because marketplaces often use a generic thumbnail, then thumbnailUri, then an image artifactUri, each on every gateway, and the loader answers a gateway's "too large" (curl exit 63 past `maxBytes`, 8 MB, mapped to `ImageLoader.Fetch.tooLarge`) by skipping that content on the other gateways and moving to the next image, since collections such as Collect United ship 11 to 15 MB display renders with 200 KB thumbnails). **Artwork cache.** The production loader (`ImageLoader.shared`) keeps every downsampled thumbnail on disk in `ArtworkCache` (`Signet/Services/ArtworkCache.swift`, `~/Library/Caches/Signet/artwork`, `nil` under the test host): IPFS content is keyed by its `<cid>[/path]`, so one entry answers every gateway's URL and never expires, other HTTPS artwork (avatars) is keyed by URL and expires after a week, "too large" is remembered for 30 days so the oversized renders cost no request on later launches, entries are `PrivateFile` PNGs, the folder is capped at 256 MB with the oldest removed first (`prune`, once per process before the first write), and the loader checks the disk for every candidate before asking the network. `ArtworkCacheTests` covers it). **NFT operations (0.9.13).** Tiles select like Finder files (click, Cmd-click, Shift-click; `NFTGridView.selection`) and a right-click opens `NFTContextMenu` for the clicked tile, or for the whole selection when the tile is in it: Transfer… and Burn… (both for one or many tokens, never across the two layers at once, never for a token whose TZIP-21 `isTransferable` is false, `NFT.isTransferable`, and only when `WalletViewModel.canTransferTokens(on:)` says the account can sign on that layer), then for a single token Open in Explorer (`Network.explorerURL(token:id:)`, tzkt.io's token page), Open on objkt.com (`objktURL`, mainnet layer 1 only), View Artwork (`NFT.artifactURLs`, the full artifact on a gateway) and the copies, then Select All / Deselect All. Both operations open `TransferNFTSheet` on `WalletViewModel.nftOperation` (`NFTOperation`: kind, tokens, layer): a stepper per token held in several editions, the recipient resolved by a `SendViewModel` as the Send sheet does (names, suggestions, tz1–tz3 only on Etherlink), or for a burn the burn address `tz1burnburnburnburnburnburnburjAYjjX` (what objkt burns to; FA2 has no standard burn entrypoint) behind an "I understand" toggle, the fee and storage burn, the password or Ledger prompt, the result with the explorer link. The chain call is `ChainService.estimateTokenTransfer` / `sendTokenTransfer` on a `TokenTransferRequest` (recipient plus `TokenTransfer` rows, at most 100): the bridge's `src/tokens.js` builds one FA2 `transfer` call per contract (`tokenTransferParams`, `from_` always the signer's own address) and sends them as one operation group through the batch form of the approved-limits path (`operations.js`: `approvedBatchEstimate`, `parseBatchLimits`, `checkApprovedBatch`, `sendApprovedBatch`; Swift `BatchLimits`, one fee/gas/storage per operation plus the reveal budget, S14) with `sendTokenTransfer` a signing call; `WalletViewModel.estimateTokenTransfer(_:on:)` returns a `TokenTransferApproval` bound to the request, layer and `BridgeContext`, and `transferTokens` refuses any other (S31). `NFTOperationTests` and `test/tokens.cjs` cover it; a live transfer has not been exercised yet.
  **Fungible token transfers.** A right-click on an Assets-tab row offers Transfer… when
  `WalletViewModel.canTransferToken` (the account signs on the token's layer and TzKT gave its
  exact balance: `AssetBalance.rawAmount` and `decimals`, kept by `TzKTService.fungibleTokens`)
  and sets `tokenOperation`, which opens `TransferTokenSheet`: an amount in the token's own
  units turned into the smallest unit exactly (`TokenTransfer.rawAmount(from:decimals:)`, no
  floating point; Max is the raw balance), the recipient as in Send, the fee and storage burn.
  It goes through `estimateTokenTransfer` / `transferTokens` like NFTs. `TokenTransfer.standard`
  is `nil` for FA2 and `"fa1.2"` for FA1.2, whose `transfer (pair from (pair to value))` is one
  call per token (`tokenTransferParams`; `TokenTransferRequest.contracts` mirrors the bridge's
  call order: an FA2 contract once at its first transfer, an FA1.2 call per transfer).
  `TokenTransferTests`; on 26 November 2026 a mixed FA2 + FA1.2 + tez group went through
  `TaquitoChainService` on Shadownet (`ooy7taSk…`, against minimal test contracts, not a
  TzKT-recognised token) and both ledgers moved exactly.
  **Domain transfers.** A right-click on a Domains-tab name the account owns and that has not
  expired (`canTransferDomain`, mainnet only) offers Transfer…, which opens
  `TransferDomainSheet` (`domainOperation`). `TezosDomain.transferParts(from:to:pointAtRecipient:)`
  decides what goes: a second-level name moves as its FA2 token on the NameRegistry
  `KT1GBZmS…` (`tokenId` from the Tezos Domains API), which changes the owner but **not** where
  the name points (checked on twenty recent mainnet transfers), so "Point it at the new
  account" (on by default) first calls `update_record` on the UpdateRecord proxy `KT1H1Mqm…`
  (`DomainRecordUpdate`: the name as UTF-8 bytes, the new address, the current owner, and the
  record's `data`, which `update_record` replaces as a whole and so is sent back unchanged).
  A subdomain has no token and is handed over by `update_record` with the new owner alone.
  The records ride in `TokenTransferRequest.records`, first in the group (only the owner may
  make them; the bridge's `domainRecordCall`, keys in byte order). Changing the address
  clears the old account's reverse record on its own. Move assets moves every live name the
  source owns, pointed at the destination, with all records in the first group; expired names
  and names that only point at the account stay and are listed; an unreadable name list stops
  the move. `DomainTransferTests`. Live on mainnet, 26 November 2026: `mytestdomain.tez` went from
  `tz1Uckcy…` to `tz1dCaMn…` pointed at it (`ooRTDQSf…`, `update_record` then the FA2
  transfer); owner and address moved and the old account's reverse record cleared itself.
  Every refresh also re-reads the Domains tab's list once it has been read
  (`refreshDomainList`, quietly), so a transfer appears when the indexer has the block.
  **Download** (the same menu, one or many tokens) saves the full artifact, or the display image when the metadata names none, through `NFTDownloader` (`Signet/Services`: the pinned `PublicHTTPClient`, gateways in turn, 256 MB cap, too large on one gateway is too large on all) into `<wallet directory>/nfts/<account address>` (or straight into `nfts` when Settings' "Arrange NFTs by address" is off; `NFTDownloadSettings`, UserDefaults `arrangeNFTsByAddress`, on by default; files saved before are not moved) as `<name> (<contract> <id>).<ext>`, the extension from the gateway's content type, else the declared format, else the URL (`fileExtension`); `DownloadNFTsSheet` on `WalletViewModel.nftDownload` shows a row per token, three at a time, with Show in Finder; the folder is not backed up. `NFTDownloadTests` covers naming, the gateway fallback and the refusals. `CreateWalletSheet` (key type is a dropdown of the supported
  schemes, tz1 first and recommended; tz6 is not offered) is reached from the hamburger menu, the
  Operations menu or Cmd-N; with no wallets `NoWalletsView` replaces the dashboard. `AddAddressSheet`
  (hamburger menu, Cmd-Shift-N) adds an address-book entry: an octez watch-only alias written to
  `public_key_hashs` only, validated by `Address.isValidAccount` (base58 checksum, so tz5/tz6 and
  KT1 pass without Taquito). Adding an address offers its TzProfiles name as the alias, and Rename has
  "Sync with TzProfile" (both via `WalletViewModel.profileName(for:)`). The wallet dropdown shows
  these under "Address book" and the header tags them "Watch only".
- The project builds with Swift 6 language mode and complete strict concurrency; keep new types
  `Sendable` and UI work on the main actor.

## Requirements and open decisions

- tz6 is two things: on Quantumnet an XMSS key (`xmpk`), on Vienna the key hash of an
  SLH-DSA key (`SLpk`), which Signet keeps only as a rescue key. The key prefix tells them apart.
- Address schemes tz1 through tz5 are supported. tz5 (ML-DSA-44, public keys `mdpk`, secret
  `mdsk` = 2560-byte secret key ‖ 1312-byte public key, signatures `mdsig`) came with Taquito
  25.1.0-beta0 (October 2026): keys are generated in the bridge with `@noble/post-quantum`
  (CryptoKit has no ML-DSA-44) and signed by Taquito's `MLDSAKey` as pure ML-DSA over the Blake2b
  digest, like Octez. **Create account no longer offers tz5** (`AddressScheme.canCreateAccount`,
  tz1 to tz4; December 2026): the Vienna protocol refuses an ML-DSA-44 key as an account of its
  own (`forbidden_signature_scheme mldsa44 implicit_account`, seen on Viennanet) and takes it only
  as a key of a stateful account's keyring. Existing tz5 keys (Quantumnet, imports) still load,
  import and sign (`isSupported`). tz6 (XMSS, public keys `xmpk`, stateful; octez keeps `xmss_slots`) is shown with a
  balance when present but cannot be created or signed with; Taquito rejects tz6 addresses, so
  `TaquitoChainService` fetches its balance by direct RPC.
- Quantumnet (Nomadic Labs' post-quantum testnet, tz5 enabled, 6 s blocks) is not on teztnets.com:
  RPC `quantumnet.pqpark.dal.nomadic-labs.com/rpc`, its own TzKT and explorer, and a PQPark faucet
  (`Network.FaucetKind.pqpark`: `GET /info`, `POST /send {to, amount}`, no proof of work) which
  `FaucetService` speaks alongside the teztnets protocol. `Network.explorerURL(operation:)` links
  operations per network (tzkt.io on mainnet, the self-hosted TzKT on Quantumnet). The Networks sheet
  has a network dropdown that picks whose node is being edited (not the network in use) and a
  Custom network defaulting to `http://localhost:8732`; nodes are shown as full URLs.
- The spec asks for Taquito "where possible". Taquito is TypeScript, so chain access goes
  through a JavaScript bundle run inside JavaScriptCore (see `TaquitoBridge/`). Key generation for
  tz1/tz3 is in Swift; secrets enter the bridge only for the one operation they sign (Taquito's
  `InMemorySigner`), and Ledger keys never leave the device. Use the bridge for RPC, forging,
  encoding, metadata and the Ledger APDU protocol.
- **Etherlink (0.9).** The layer 2 rollup is reached through its Tezos-style ("michelson")
  RPC, where tz1, tz2 and tz3 keys are used directly (tz4 and tz5 are not accepted by the
  rollup yet). `Network.l2DefaultRPCURL` ships the endpoint for Mainnet
  (`michelson.etherlink.mainnet.octez.io`, chain `NetXohUVN5QWR4f`) and Shadownet
  (`michelson.etherlink.shadownet.octez.io`, chain `NetXtLrzvQDobza`); `l2Enabled` is on by
  default for Mainnet, Shadownet and Previewnet (`l2EnabledByDefault`; 0.9.23) and off elsewhere,
  and `l2RPCURL` is the node in use. Layer 2 was on by default in 0.9 and 0.9.1 and off from
  0.9.2, so `AppState.turnLayer2OnOnce` drops a saved "off" for Mainnet and Shadownet once, on
  the first launch of 0.9.23, and records `layer2TurnedOnByDefault` so a later "off" sticks. The Networks sheet has "Enable Layer 2"
  and a "Layer 2 Michelson node" field per network (same URL policy as the layer 1 node; the
  word Etherlink is kept for the dashboard row only),
  saved in `AppState.l2Enabled` / `l2NodeURLs` only where they differ from the defaults.
  `TaquitoChainService.etherlinkBalance` checks the pinned Etherlink chain id, then reads
  `…/contracts/<pkh>/balance` from the Etherlink node (an unseen account is 0; reveal state is
  not shown). `WalletViewModel.etherlinkRow` adds the Etherlink row (logo `EtherlinkLogo`,
  symbol tz, no breakdown) under the tez row only when `network.hasL2` and the key is usable
  there and the account is on layer 1 (the "Key not found on chain" state shows no rows); an
  unreachable Etherlink node blanks that row alone (`AssetBalance.unavailable`). **Bridge (0.9.1).** "Bridge…" (burger and Operations
  menus, shown when `WalletViewModel.canBridge`: `Network.canDepositToL2`, a tz1 to tz3 account
  we can sign for) opens `BridgeSheet`: Tezos left, Etherlink right, the arrow between them the
  direction, an amount, and Fast / Slow for Etherlink → Tezos. A deposit is a layer 1 transfer
  to Etherlink's bridge helper (`Network.l2BridgeHelper`, `deposit %evm_address %l2_address`,
  mainnet `KT1Wj8SUGmnEPFqyahHAcjcNQwe6YGhEXJb5`, Shadownet `KT19aBsSWvWtvEkbiqReJnD8UzQMWcD8SHUD`)
  naming the Smart Rollup (`l2Rollup`) and routing data for the same tz address on the
  Michelson interface, `0x01 ++ rlp([[0x01, forged address], []])` as baking-bad's
  `xtz_deposit_michelson.py` builds it (`src/bridge.js`, `michelsonRoutingData`; vectors in
  `test/bridge.cjs`); `estimateEtherlinkDeposit` / `sendEtherlinkDeposit` go through the
  approved-limits path and `WalletViewModel.bridgeToEtherlink` waits for the layer 1 block (the
  rollup credits the account within about a minute). **Etherlink → Tezos.** Slow withdrawals from Michelson-interface accounts work wherever
  Layer 2 is on (`WalletViewModel.canWithdrawFromEtherlink`, the Bridge rules). The October
  2026 belief that Etherlink did not offer them was wrong: on 26 November 2026 they worked on
  Previewnet (Etherlink 8.0) and on Shadownet's Etherlink (a 7.x kernel); mainnet (7.3) was
  not tried with real tez. A withdrawal is the gateway's `%call_evm` to the EVM tez withdrawal
  precompile `0xff00000000000000000000000000000000000001`, `withdraw_base58(string)` with the
  account's own tz address ABI-encoded, tez attached (`src/bridge.js` `withdrawParams` /
  `estimateEtherlinkWithdrawal` / `sendEtherlinkWithdrawal`, a signing call, receiver always
  the signer); the gateway passes the tez on as the call's value, and the precompile emits the
  withdrawal from the account's EVM alias (the old-style one before 8.0) to the tz receiver.
  `estimateBridgeWithdrawal` returns a `BridgeEstimate` with `isWithdrawal`, and
  `bridgeToTezos` refuses any other estimate (S31) and waits for the Etherlink block. The tez
  reach layer 1 once the rollup's commitment is cemented (challenge window about 14 days on
  Shadownet and mainnet); on Shadownet an executor account runs the outbox messages, so
  nothing is claimed by hand. 8.0 refunds unused gas, so the fee paid can be below the
  estimate. Fast withdrawals are shown but not offered. `EtherlinkLiveTests.
  withdrawsFromPreviewnetToTezos` is the live check. `ShadownetBridgeTests` is the live deposit round trip. **Send on Etherlink.** `Network.layer2`
  is the Michelson interface as a network of its own (the Layer 2 node, its pinned chain id,
  Etherlink's TzKT `api.etherlink.tzkt.io` / `api.shadownet.etherlink.tzkt.io` and explorer,
  `layerNumber` 2) and `WalletViewModel.layer2Chain` a chain service for it; the Send sheet's
  `ChainSidePicker` (the same logo-and-pop-up as Receive, `Signet/Views/ChainSidePicker.swift`)
  rebuilds its `SendViewModel` on that service with `implicitAccountsOnly`, so on Etherlink the
  recipient must be a tz1, tz2 or tz3 account (contracts and tz4 are refused and never
  suggested), the spendable figure is the Etherlink balance, and estimate, send, confirmation
  wait, journal and explorer links all go through the Layer 2 node unchanged. Each side is one
  immutable `SendSheet.SideContext` (network, chain service, spendable, recipient rule) captured
  by `SendSheet.capture(model)` when the sheet opens (S31): the network shown and linked to is
  always the one the service talks to, Settings changes after opening change nothing in the
  sheet, and there is no Etherlink side at all (no fallback to layer 1) unless both its network
  and service existed then. Deposits are bound the same way: `estimateBridgeDeposit` returns a
  `BridgeEstimate` carrying the `BridgeContext` (account, whole network with node and Layer 2
  settings, directory revision and context generation) it was made in, plus its approved amount.
  Switching away and back invalidates the estimate too; it is refused if the context moved during
  the estimate, and
  `bridgeToEtherlink(amount:approved:passphrase:)` throws `WalletError.contextChanged` unless the
  context and amount are still the same; `BridgeSheet` re-estimates whenever they change and
  retains the submitted account/network/amount for the result and explorer link.
  `EtherlinkLiveTests.sendsTezBetweenAccountsOnEtherlink` is the live round trip.
  **Send to a 0x address (December 2026).** The Etherlink side of Send also takes an EVM
  address (`SideContext.acceptsEVMAddresses`, `SendViewModel.evmRecipient`): `EVMAddress`
  checks EIP-55 when the case is mixed, the amount must be whole mutez, and the tez go as an
  `EVMCall` with no calldata through the gateway's generic `%call`
  (`estimateEVMCall` / `sendEVMCall`, approved limits, sent from the account's alias). One of
  our accounts' own EVM addresses (`EtherlinkAlias.address(for:)`) is named as such, the
  sender's own is refused, and the layer 1 side points the user at Etherlink. The result shows
  the EVM transaction hash (`EVMCall.transactionHash`). Mainnet, Shadownet and Previewnet
  gateways all have `%call` (checked 9 December 2026). `SendToEVMAddressTests`.
  **EVM calls (EVM dApps; design and Previewnet spike in `docs/spec/EVMdapps.md`).** A tz1–tz3 account acts on the EVM side as its Etherlink 8.0 alias
  through the gateway's generic `%call`: a POST to `http://ethereum/<0x address>` with the raw
  calldata as body (empty for a plain transfer) and the tez attached as `msg.value`; the alias is
  both `msg.sender` and `tx.origin`, any selector works (unlike `%call_evm` and octez.js's
  `buildMichelsonToEvmCall`, which need the method's signature), and a call that would revert
  fails at the estimate. `EVMCall` (`Signet/Models/EVMCall.swift`) takes a dApp's
  `{to, data, value}` (wei as a hex quantity or decimal, converted to mutez exactly; finer than
  a mutez or above 2⁵³ is refused; calldata up to 64 KB) and computes the EVM-side hash
  (`transactionHash(forOperation:)`, Keccak-256 of "evm" ‖ the operation hash bytes, octez.js's
  `getEthereumTransactionHash`). `ChainService.estimateEVMCall` / `sendEVMCall` (Layer 2 services
  only; bridge `evmCallParams` / `estimateEvmCall` / `sendEvmCall`, a signing call) go through
  the approved-limits path. `Network.l2EVMRPCURL` / `l2EVMChainID` name the EVM side (mainnet
  42793, Shadownet 127823, Previewnet 128064) and `EVMNode` reads receipts, balances, code and
  the chain id there. The alias's EVM balance is always 0 (an EIP-7702 forwarder passes tez on).
  Message signing is possible on Etherlink through the `AliasForwarder`'s ERC-1271
  `isValidSignature`: the tz key RAW-signs `blake2b(digest)` and the answer is the 64-byte
  signature, ERC-6492-wrapped with the gateway's `materializeAlias` while the alias has no code
  (see `docs/spec/EVMdapps.md`; not built yet). `EVMCallTests`,
  `test/bridge.cjs`, and `EtherlinkLiveTests.callsTheEVMSideOfPreviewnetFromATezosAccount`.
  **WalletConnect (EVM dApps, December 2026, branch `claude@walletconnect`).** Signet's own
  implementation of the WalletConnect v2 wallet side, from the protocol rather than Reown's
  SDK, whose "WalletConnect Community License" (August 2025: 500 MAU cap, Reown owns changes)
  does not suit an MIT app (Chris's decision, 10 December 2026). **The protocol is a JavaScript
  library in the bridge, `TaquitoBridge/src/walletconnect/`** (Chris's decision, 10 December
  2026, so the Windows and GTK ports, which embed the same bundle, share it; self-contained, no
  Signet imports, MIT, fit to be split out or offered to octez.js later): `protocol.js` (the
  `wc:` URI, X25519 + HKDF-SHA256 session keys, topics, ChaCha20-Poly1305 type 0/1 envelopes,
  the relay's EdDSA JWT, JSON-RPC with ids kept as decimal strings since they pass 2^53, error
  codes, proposals and the eip155 namespace Signet approves), `evm.js` (reading
  `eth_sendTransaction` into `{to, data, mutez}`, EIP-191 and EIP-712 digests, the alias
  signature: raw 64 bytes, ERC-6492-wrapped with the gateway's `materializeAlias` while the
  alias has no code, and `evmTransactionHash`), `relay.js` (`RelayClient` over any standard
  WebSocket: `irn_subscribe`/`irn_batchSubscribe`/`irn_publish`/`wc_approveSession`, acks,
  back-off reconnect) and `wallet.js` (`WalletConnectWallet`: pairs, keeps sessions, queues
  proposals (4) and requests (16), answers `eth_accounts`, `eth_chainId` and
  `wallet_switchEthereumChain` itself, refuses other chains (4902), other addresses (4100),
  other methods (4200, `eth_sign` included) and typed data whose domain names another chain).
  `test/walletconnect.cjs` checks it against vectors from @noble/*, @walletconnect/relay-auth
  (MIT) and viem, and plays a dApp end to end. `src/walletconnect-host.js` is Signet's glue
  (`wcStart`, `wcPair`, `wcApprove`, `wcReject`, `wcRespondError`, `wcRespondTransaction`,
  `wcRespondSignature`, `wcDisconnect`, `wcSnapshot`; none signs). A host provides three
  things: `__signet.websocketOpen/Send/Close` (the polyfills' `NativeWebSocket`, handed to the
  relay client explicitly and never installed as a global, so the Octez Connect SDK cannot see
  it), `__signet.storageGet/Set("state")` and `__signet.walletConnectEvent`. On macOS
  `WalletConnectManager` (per wallet directory) runs it in a `TaquitoBridge` of its own (a read
  timing out on the shared bridge cannot drop a session; a "stopped" event restarts it from
  disk), with `WalletConnectStorage` (private `walletconnect.json`, not backed up) and
  `WalletConnectSocketPolicy.factory`, which opens `wss://relay.walletconnect.org` and nothing
  else (`URLSessionBridgeWebSocket`, 1 MB frames; a bridge without a factory refuses every
  socket); it mirrors the library's snapshots (`WalletConnect.Snapshot`, decoded item by item)
  for the sheets. The relay needs the Reown project id in `Info.plist`
  `SignetWalletConnectProjectID` (empty: `WalletConnect.projectID` is `nil`, the sheet says so
  and nothing pairs). A `wc:` code goes into the dApps sheet like any other (Scan QR code
  classifies `.walletConnect`; `signet://wc?uri=…` links too), which lists the sessions beside
  the Octez Connect ones. Sheets (`WalletConnectSheets.swift`): the proposal sheet picks
  the account (`walletConnectAccounts`: tz1–tz3 that sign) and chain (`walletConnectChains`:
  each offered network's Layer 2 with `l2EVMChainID`); the request sheet shows the call or
  message. `eth_sendTransaction` is `estimateWalletConnect` / `approveWalletConnect` (an
  `EVMCall` through `%call`, approved limits, an outstanding operation from the account waited
  for first, a lost reply waited on and never re-signed, then `respondTransaction` with the
  operation hash). `personal_sign` and `eth_signTypedData_v4` are `signWalletConnect`: the key
  signs the library's 32-byte digest with no watermark (Taquito hashes it with Blake2b, which
  is what the `AliasForwarder`'s ERC-1271 checks) and `respondSignature` passes whether the
  alias has code (`evmCodeReader`). `WalletConnectTests` runs the real bridge behind a fake
  relay socket with a CryptoKit dApp. **Live, 10 December 2026:** Chris paired with metals.io
  through the real relay (Signet's own Reown project id, `Info.plist`) and signed its login
  message with the alias, both with a linked account (plain 64-byte signature) and with a fresh,
  never-linked one (ERC-6492-wrapped). A transaction went through too: from the Etherlink
  Blockscout explorer (explorer.etherlink.com, Write contract over WalletConnect), WXTZ
  `approve(0x…01, 0)`, EVM tx `0xfa57e07d…`, status 1, `Approval` logged by WXTZ with the
  alias as owner. dApps that check the alias's EVM balance first (metals.io) refuse before
  asking: the alias's balance is always 0, which only Etherlink can change. Privy's own WalletConnect sign-in fails on Etherlink, apparently Privy's ERC-1271 chain
  gating (its accept-all diagnostic fails too), not Signet.
  **Move assets.** "Move assets…" (both menus, under Bridge, enabled by
  `WalletViewModel.canMoveAssets`) opens `MoveAssetsSheet`: From (an implicit account we can
  sign for, `moveSources`, the selected one first) and To (any other implicit account in the
  list or address book, `moveDestinations`; contracts are never offered), then a one-way
  warning to accept, and a second one when Signet cannot sign for the destination
  (`holdsKey(of:)`), then the review. `planMoveAssets` (`WalletViewModel+MoveAssets.swift`)
  refuses staked or unstaking tez (frozen or finalizable) and a registered baker, and refuses
  an NFT listing that is unavailable or partial (emptying the account would strand what was
  not listed); it plans each layer, Tezos and (with Layer 2 on, both accounts tz1–tz3)
  Etherlink, as FA2 transfers of every transferable NFT, all editions, in groups of at most
  `maxTokens`, plus the tez sweep: `TokenTransferRequest.tezMutez` appends a plain tez
  transfer to the recipient as the last operation of the last group (`tokenTransferParams`
  in `src/tokens.js`; the request may then hold no tokens), priced with a 1 mutez placeholder
  and sent as the spendable tez less every group's fee and storage burn. Soulbound NFTs
  (`isTransferable` false) stay and are listed. `moveAssets` sends the groups one at a time
  through `sendTokenTransfer` with the approved limits, waits for each block, checks the
  `operationContext(for:)` of the source before each, and reports each group to the sheet;
  a failure part way leaves what went through listed. Fungible tokens and domains are not
  moved yet. Fungible tokens move too: every Assets-tab token with an exact balance
  (`AssetBalance.rawAmount`), all of it, in the same groups as the NFTs; one without is
  listed as staying. Tezos Domains names move too (see Domain transfers).
  `MoveAssetsTests`; nothing has been exercised live yet.
  **EVM alias (0.9.3; derivation moved to Etherlink 8.0, November 2026).**
  `EtherlinkAlias.isOffered` is `true` again: Receive offers the EVM side wherever Layer 2 is
  on, and each network shows the address once its node runs Etherlink 8.0 ("Horus", mainnet
  activation planned for 30 November 2026). `EtherlinkAlias.address(for:)` computes
  8.0's recoverable alias (RFC-26051, rescue accounts v1) for tz1–tz3: the CREATE2 address,
  through the Safe singleton factory, of an EIP-1167 proxy to the account type's rescue
  implementation with the 20-byte key hash appended, constants as in octez.js's `alias.js`;
  tz4, tz5 and KT1 keep the old Keccak-256 of the base58 address (`legacyAddress`). The
  vectors in `KeccakTests` were checked against octez.js and Previewnet's gateway. A node
  still on the old kernel answers `resolveAddress` with the legacy address, which
  `aliasStatus` turns into `EtherlinkAliasStatus.awaitingUpgrade`: Receive says the address
  waits for the upgrade, and `linkToEtherlink` refuses (`ChainError.etherlinkAliasNotUpgraded`)
  so no old alias is ever made. On 26 November 2026 Previewnet ran 8.0 (its gateway also has
  a new `%materialize_alias (pair string string (option string))`, not used yet) and Shadownet
  and mainnet Etherlink did not. `EtherlinkLiveTests.previewnetAnswersTheEtherlink8Alias` and
  `linksAFreshAccountToItsEtherlinkAlias` (both on Previewnet) are the live checks; the
  `%call_evm` no-op still links on 8.0.
  What follows describes the feature as built. The account's EVM-side address is a pure function of the tz address, but
  the rollup only creates the account behind it (EIP-7702 delegation to the shared
  AliasForwarder, which passes tez on to the tz account) when the account makes its first
  cross-interface call; before that, tez sent to the alias sit at an address nobody controls,
  a later link does not sweep them, and a layer 1 deposit into a linked alias fails OutOfGas
  on the current kernel (only an EVM-side transfer with enough gas forwards). So Receive shows
  the 0x address only when the gateway's `resolveAddress` view (Tezos runtime 0 → Ethereum 1)
  on the Layer 2 node says it is recorded (`EtherlinkAliasStatus.linked`; derived is
  `.unlinked`), and otherwise offers "Link to Etherlink" (or, when the account holds no tez on
  Etherlink, or the node refuses the estimate as an empty implicit contract or balance too low,
  `ChainError.cannotPayFee`, says so in words and points at Bridge… instead of showing the
  node's text): a zero-tez `%call_evm` no-op from the
  account to the Michelson gateway `Network.etherlinkGateway`
  (`KT18oDJJKXMKhfE1bSuAPGp92pYcwVDiqsPw`, the same on every Etherlink network), paid on
  Etherlink, through the approved-limits path (`src/bridge.js` `linkParams` /
  `estimateEtherlinkLink` / `sendEtherlinkLink`; `sendEtherlinkLink` is a signing call).
  `ChainService.etherlinkAliasStatus` / `estimateEtherlinkLink` / `sendEtherlinkLink` exist on
  a Layer 2 service only (`ChainError.notALayer2Service` otherwise) and
  `WalletViewModel.etherlinkAliasStatus` / `estimateEtherlinkLink` / `linkToEtherlink` use
  `layer2Chain`. `EtherlinkLiveTests.linksAFreshAccountToItsEtherlinkAlias` is the live check.
- **Shielded transactions (TzEL).** "Shielded settings…" (both menus, under Networks;
  `ShieldSettingsSheet`, `isPresentingShieldSettings`) has a layer 1 network dropdown, then
  for that network the switch (`Network.shieldedEnabled`, off by default, saved in
  `AppState.shieldedEnabled` only where on; `WalletViewModel.isShieldedEnabled(for:)` /
  `setShieldedEnabled(_:for:)`, `Network.usingShielded(enabled:)`), a field per item of the
  deployment (`ShieldedConfig.Setting`: rollup node, rollup, bridge ticketer, operator,
  proving service, producer fee, producer address as the producer's payment-address JSON;
  each validated by `Setting.normalised`, applied through `setShieldedSetting` /
  `useDefaultShieldedSetting`, kept in `AppState.shieldedSettings` only where it differs from
  what Signet ships, blank where it ships nothing) and the operator token.
  `Network.shieldedDefault` is the shipped deployment (`ShieldedConfig`, Shadownet only, its
  producer address the bundled `tzel-shadownet-producer.json`) and `shielded` the one in use:
  `AppState.resolved` overlays the saved items on the shipped ones (`shieldedFields`) and
  builds `ShieldedConfig(fields:)`, `nil` until every item is there, so any network can be
  filled in by hand and shields once complete (`shieldedAvailable` only says a network is
  known to have shielded transactions). The Networks and Shielded settings sheets explain their sections
  through an ⓘ beside each title (`SectionHeader` in `NetworkSettingsControls.swift`, a
  popover on hover) rather than footer paragraphs; `SettingField` is the shared text setting. With the switch on and a config, the
  dashboard's **Shielded** row (`AssetBalance.Kind.shielded`, logo `ShieldLogo`, under
  Etherlink or tez, hidden when the account is not on chain) is the wallet's unspent notes,
  found by scanning the rollup (`WalletViewModel.scanShielded`: new tree positions since the
  saved cursor decrypted in the bridge with the viewing keys, nullifiers that spend ours, the
  deposit pools' balances as a detail line; an unreachable rollup blanks the row); without a
  config it is the 0 placeholder. **The protocol is implemented here, not bundled** (Chris's
  decision): the primitives are in the bridge, `TaquitoBridge/src/tzel.js` (felts and tags,
  BLAKE2s-251 with the spec's personalizations, key hierarchy, ML-KEM-768 via noble, note
  AEAD, detection tags, memo hash, WOTS+ w=4 and the 65536-leaf XMSS auth tree, Merkle roots
  and paths, commitments, nullifiers, note acceptance, sighash fold, canonical wire forms,
  deposit pools, the shield sighash and witness, kernel inbox wire version 17), checked by
  `test/tzel-vectors.cjs` against the tzel repository's cross-implementation vectors read from
  a checkout (`TZEL_VECTORS` or `../tzel`; skipped without one; `TZEL_FULL=1` also builds the
  three full auth roots in JavaScript, minutes each) and by `test/tzel-shield.cjs` (the
  ticketer call, pool ids, notes, signature, witness and the wire bytes of a sample shield
  message against the reference crate's encoding). The tzel licence forbids copying its code
  or vectors into this repository. **Native hashing.** An address's auth tree is 44 million
  BLAKE2s hashes, so `Signet/Services/tzel_blake2s.c` (BLAKE2s-256, the WOTS+ leaf, the tree
  node; compiled `-O3` in every configuration via `project.yml`, reached through
  `Signet/Signet-Bridging-Header.h`) builds the leaves across every core in about 2 s
  (`XMSSAuthTree.buildLeaves`; `Blake2s` wraps the hash); `ShieldedTests` checks it against
  the RFC vector, the bridge's leaves and the vectors' roots. **Wallet state.**
  Each tz account has its own shielded wallet (`ShieldedWallet`,
  `Signet/Services/ShieldedWallet.swift`: a random master key, clear like an unencrypted tz
  key; addresses with their payment-address fields and next WOTS+ key index; deposit pools;
  notes; scan cursors), so the Shielded row is that account's. They share one file per chain
  in the wallet directory, `tzel-<chain>.json` (`ShieldedWalletFile`, version 2, a
  `PrivateFile` in the backup file list), keyed by address, which also holds the network's
  operator bearer token (entered in the Networks sheet, never in the app state or the
  repository). A version 1 file (one wallet for the whole network) is read as `legacy` and
  adopted on the next refresh by the account that funded its first deposit (TzKT's sender of
  the pool's operation), else the selected account (`adoptLegacyShieldedWallet`). The 2 MB
  leaves are `tzel-<chain>-<account>-auth<j>.bin` beside it, not backed up, rebuilt from the
  master key when missing. `FileShieldedWalletStore` / `InMemoryShieldedWalletStore` behind
  `ShieldedWalletStore`; **every write made after an `await` goes through
  `update(account:initial:_:)`**, one locked read-change-write of the wallet as it is on file
  at that moment (the file store keeps one in-process lock per wallet file), because the scan
  runs from its own task while the main actor spends key indexes: a key index is taken from
  the wallet on file *now*, never from a copy read before the network was awaited, and the
  scan writes by `ShieldedWallet.merging(scan:since:)`, a three-way merge that lands its
  notes, cursors and record progress without rolling back an index, an address, a pool or a
  record added meanwhile (found live: the refresh started after a shield was still scanning
  when the unshield spent the next WOTS+ key, and its save undid that); the model takes a `shieldedStoreFactory` and a
  `shieldedRollupFactory` (`ShieldedRollup`: `RollupNodeService` over `BoundedHTTP`, or the
  tests' `MockShieldedRollup`). **Shield tez** ("Shield tez…" in both menus when
  `WalletViewModel.canShield`; `ShieldSheet`) is two steps run back to back
  (`WalletViewModel+Shielded.swift`): `prepareShield` checks the rollup node serves the
  configured rollup, has its verifier installed and names our ticketer, makes the wallet and
  its first address if needed, and reserves a deposit pool (`pubkey_hash =
  fold(0x04, auth_domain, auth_root, pub_seed, blind)`, the blind derived as the reference
  wallet does) that is on file before any tez move; `estimateShield` prices the layer 1 call
  (`estimateShieldDeposit` / `sendShieldDeposit` in `src/shield.js`: the ticketer's
  `mint (pair (bytes %receiver) (address %rollup))` with the ASCII of `deposit:<hex>`, through
  the approved-limits path, S14/S15) and reads the rollup's fee of the moment; `shieldTez` is
  refused without the operator token (so no tez are parked unshieldable), records the deposit
  hash before waiting for the block, then `shieldPool` waits for the rollup to credit the pool,
  takes the rollup fee (`RollupState.requiredTxFee`, 0.1 tez doubling per private transaction
  beyond the second in a level) and the producer fee off the balance, spends the address's next
  key index on disk *before* signing, has the bridge build the two output notes (to ourselves
  with an outgoing-recovery record, and the producer-fee note), the sighash, the WOTS+
  signature and the 171-word Cairo witness (`tzelBuildShield`, which also checks the pool id,
  signing seed and native auth path against the address), sends the witness to the proving
  service (`POST /v1/jobs`, long-polled), encodes the kernel message
  (`tzelEncodeShieldMessage`, refusing a proof whose public outputs are not the nine signed)
  and hands it to the operator with the bearer token, polling to `submitted_to_l1`. A deposit
  whose shield did not finish stays listed in the sheet ("Deposits waiting to be shielded")
  for `shieldPool` to retry; a drained pool whose note the scan has seen is retired.
  `ShadownetShieldTests` is the live round trip (with `SIGNET_TZEL_OPERATOR_TOKEN` the note is
  seen in the scan; without it the operator's refusal is the expected end and the pool stays
  funded). The rollup node and operator speak plain HTTP, exempted from App Transport
  Security for those two hosts alone in `Info.plist`. **Unshield tez** ("Unshield tez…"
  beside Shield; `UnshieldSheet`) spends one to seven of the account's notes (largest first,
  `selectNotes`) for `v_pub` tez to a tz or KT1 account on layer 1: `estimateUnshield` reads
  the rollup's fee of the moment and picks the notes; `unshieldTez` scans again (the wallet
  keeps every commitment it has read, `leafCms`, so the 48-deep Merkle paths come from the
  bridge's `merklePath` and the builder refuses a copy that does not hash to the rollup's
  `tree/root`), refuses a changed fee or a spent input, makes a fresh address for the change
  and builds its tree, spends every input's next WOTS+ key index on disk *before* signing,
  then `tzelBuildUnshield` (sighash `fold(0x02, auth_domain, root, nullifiers…, v_pub, fee,
  recipient_id, cm_change, mh_change, cm_fee, mh_fee)`, one signature per input from its own
  address, the `6 + 206n + 15`-word witness; `test/tzel-unshield.cjs` checks it and the tag 4
  wire against the reference crate's bytes), `run_unshield` at the proving service,
  `tzelEncodeUnshieldMessage` and the operator. The withdrawal (`ShieldedWithdrawal`) is on
  file as soon as the operator has it and its notes stay reserved (the row's "Leaving in an
  unshield" line; `availableNotes`) until the scan sees their nullifiers; it is then matched
  to the rollup node's pending outbox message (`/local/outbox/pending`, the ticketer's `burn`
  for the recipient as forged, `Address.forgedContract`, and the amount) and, once
  `/global/block/cemented/level` has passed its level (about 14 days), the sheet's Execute
  button runs `estimateWithdrawalExecution` / `executeWithdrawal`: the node's outbox proof
  and Taquito's `smartRollupExecuteOutboxMessage` through the approved-limits path
  (`sendOutboxExecution` is a signing call). An operator failure drops the record so the
  notes are free again; `forgetWithdrawal` does the same by hand for one never delivered.
  The layer 1 execution has not been exercised live yet. **Send shielded** ("Send
  shielded…"; `SendShieldedSheet`) is a private transfer: the same preparation as an unshield
  (`prepareSpend`, always with a change address, since the kernel takes exactly three output
  notes), then `tzelBuildTransfer` (sighash `fold(0x01, auth_domain, root, nullifiers…, fee,
  cm_1, cm_2, cm_3, mh_1, mh_2, mh_3)`, the `4 + 206n + 24`-word `run_transfer` witness, the
  recipient's note with the memo and role `transfer_recipient`, the change note, the producer
  note; `test/tzel-transfer.cjs` checks it and the tag 3 wire against the reference crate's
  bytes), `run_transfer` at the proving service, `tzelEncodeTransferMessage` and the operator;
  the transfer (`ShieldedTransfer`) is on file as soon as the operator has it and its notes
  stay reserved until the scan sees them spent;
  `ShadownetShieldTests.sendsAShieldedTransferOnShadownet` is the live round trip between two
  faucet-funded accounts (it needs the token). **A shielded recipient is the payment address
  itself**, the 2496-byte record (diversifier, auth root, public seed, nullifier tag, two
  ML-KEM-768 keys): the protocol has no short form, so wallets exchange the reference JSON and
  compare a fingerprint, the BLAKE2s-251 of the canonical record (`tzelPaymentAddress`,
  `WalletViewModel.shieldedRecipient(from:)`). "Shielded address…" (`ShieldedAddressSheet`)
  shows the account's newest address as that JSON with its fingerprint and a Copy button
  (`shieldedReceiveAddress`), makes a fresh one on request (`makeShieldedAddress`, so two
  payers cannot tell they paid the same wallet), and keeps the network's shielded address
  book (`ShieldedContact`, in `tzel-<chain>.json` beside the token, shared by every account;
  `addShieldedContact` / `removeShieldedContact`). A received note keeps its memo
  (`ShieldedNote.memo`). The research, verified Shadownet
  parameters and the step plan are in `docs/tzel/RESEARCH.md` (section 8); the spec note is
  `docs/spec/shield.md` and the protocol is https://github.com/trilitech/tzel/.
- **Shadownet (Previewnet)** (`Network.shadownetPreviewnet`) is Tezos X Previewnet
  (github.com/trilitech/tezos-x-previewnet), a second Etherlink-style rollup on Shadownet: layer 1
  is Shadownet's (node, chain id, TzKT, faucet, shielded pool and pending operations are shared),
  Layer 2 is the Previewnet rollup (`sr1BvTT7tVNneG2TeP18sixq57TxsZELebLu`, Michelson node
  `michelson.previewnet.tezosx.nomadic-labs.com`, chain `NetXY2oPPzkxUW1`, bridge helper
  `KT1DUaf49SNALJRSB8R45TvEtgVi2xZnCh8B` with the same `deposit` entrypoint as Etherlink's, TzKT
  `api.previewnet.tezosx.tzkt.io`). Its Layer 2 is on by default (`l2EnabledByDefault`; saved
  state records only a differing choice), it is named on screen by `l2Name` ("Previewnet": the
  dashboard row, Bridge, the Send chain picker, the activity toggles) and its `layer2` chain is
  `l2Chain` "previewnet". The badge, Networks and Shielded settings list
  `WalletViewModel.offeredNetworks`, which shows it only while Shadownet has Layer 2 on or it is
  in use, and dApps are served its Layer 2 only then. It carries no `dappType` (a dApp asking for
  "shadownet" gets Shadownet) and Octez Connect has no Previewnet type, so dApps reach its rollup
  only by naming its node as a custom network. Previewnet is reset from time to time; the rollup,
  helper and chain id then change here.
- Networks live in `Network.swift` (`Network.all` is what Settings offers). Ghostnet was retired in
  2026; Shadownet is the long-running public testnet and the bridge tests use it. Weeklynet
  restarts every Wednesday and its hosts carry the launch date, so `Network.weeklynet` builds the
  URL from the most recent Wednesday (UTC). The protocol testnets are listed under their own names (`Network.ushuaianet`, and `Network.viennanet` for the Vienna proposal since December 2026, chain ids pinned) rather than teztnets.com's "currentnet" and "proposednet" aliases, because TzKT names its instances after the protocol (api.ushuaianet.tzkt.io) and the aliases have no indexer; remove an entry when its network is retired. Shadownet, Bakingnet, Ushuaianet and Viennanet link to their tzkt.io explorers.
  Each `Network` has a `defaultRPCURL` and the `rpcURL`
  in use: the Networks sheet (`NetworksSheet`, "Networks…" in the burger and Operations menus
  and at the foot of the network badge, `isPresentingNetworks`) shows the network as a dropdown
  with a free-text node field beneath it, plus a Links section where the TzKT API, block
  explorer and faucet of each network can be replaced or turned off (`Network.Service`,
  `tzktURL`/`explorerURL`/`faucetURL` beside their `default…` twins, saved in
  `AppState.serviceURLs` only where they differ, "" for off; mainnet never offers a faucet,
  `Network.offers(_:)`), and
  `WalletViewModel.setNode` / `useDefaultNode` replace the node for the current network only.
  Custom nodes are kept per network name in `AppState.nodeURLs`; `switchNetwork(to:)` applies
  the saved one (assigning `network` directly uses whatever node the value carries). The chosen
  network, node and selected wallet are remembered in `~/.signet/state` (`FileAppStateStore`); `WalletViewModel.network` rebuilds the chain service via
  `chainFactory` when it changes. `SettingsView` is the standard macOS Settings scene (Cmd-comma),
  also reachable from the burger menu; it holds appearance, Buy, wallet directory, backups,
  updates and developer settings, nothing about nodes. Current RPC URLs are listed at
  https://teztnets.com/teztnets.json.

## Taquito bridge

**The library is octez.js, not Taquito (November 2026).** Since December 2026 the bridge
builds against a vendored octez.js 26.0.0 (`TaquitoBridge/vendor/octez.js`: tarballs made with
`npm pack`, `file:` dependencies and `overrides` in `package.json`): Arthur Breitman's public
`murbard@stateful-accounts` branch of trilitech/octez.js with our patches in
`vendor/octez.js/patches` (the constants fix, and Vienna's formats: SLH-DSA keys and
signatures, the rescue key and upgrade, the 32-byte authenticator hash). Its README says how to
rebuild the tarballs; go back to a published release once octez.js ships Vienna's stateful
accounts. octez.js is
Trilitech's fork of Taquito with the same API under other package names (`@taquito/taquito` →
`@tezos-x/octez.js`, `@taquito/<x>` → `@tezos-x/octez.js-<x>`); where this file says Taquito,
read octez.js. The Swift names (`TaquitoBridge`, `TaquitoChainService`, `taquito-bridge.js`)
are unchanged. Two things differ from Taquito and matter here: the crypto packages the bridge
imports itself (`@noble/*`, `@scure/bip39`, `@stablelib/nacl`, `bs58check`) are declared in
`package.json` because octez.js hoists them differently, and octez.js's HTTP client retries a
failed request once on its own, injection included; `src/polyfills.js` sets
`process.env.OCTEZJS_HTTP_RETRY_COUNT = "0"` before the library loads, so a lost reply is still
Signet's to judge (S15) and `test/approved-limits.cjs` fails if an injection call never
settles. Octez Connect is vendored too (`TaquitoBridge/vendor/octez.connect`, 5.0.6 from the
branch of trilitech/octez.connect#108, which lets wallets share `tza` accounts; its README says
how to rebuild it); go back to a release once #108 ships.

**`TaquitoBridge/` is the git submodule `signet-bridge`** (github.com/drchrispinnock/signet-bridge,
split out on 22 December 2026 with its history so the Windows and GTK ports share it; its
README documents the host contract). It is a small npm package that bundles the library (plus
its `ledger-signer` and `@ledgerhq/hw-transport`) and the polyfills (`src/polyfills.js`: timers,
fetch, TextEncoder, crypto.getRandomValues, Buffer, WebSocket) into `dist/taquito-bridge.js`,
which is committed **in signet-bridge** and shipped as an app resource (`project.yml` takes
`TaquitoBridge/dist/taquito-bridge.js`). Clone Signet with `--recurse-submodules`, or run
`git submodule update --init` after cloning. A bridge change is made in signet-bridge: work on a
`claude@…` branch there, rebuild, commit the bundle with the source, merge to its `main`, raise
`version()` and `package.json` and tag `v<version>` when the export surface or host contract
changes; then advance the pin here (`git -C TaquitoBridge checkout <tag>`, commit the submodule)
and update `TaquitoBridgeTests` (the version, and `TaquitoBridge.signingCalls` when the bridge's
`signingCalls()` changed):

```sh
cd TaquitoBridge && npm ci && npm run build && npm test   # minified; `npm run build:dev` keeps a source map
```

signet-bridge's CI rebuilds the bundle from the lockfile and refuses a difference, and
Signet's release workflow does the same for the pinned commit and refuses a pin that is not a
tagged release (dev pre-releases excepted). signet-bridge's `main` builds on published octez.js;
its `vienna` line carries the vendored octez.js with Vienna's stateful accounts and is pinned
only by the dev line (see Branches).

On the Swift side `TaquitoBridge.swift` owns the `JSContext` on a serial queue, installs the
`__signet` native object the polyfills call for timers, HTTP (URLSession), randomness and Ledger
HID exchanges (`LedgerHID`), and
exposes `call(name, args, timeout:)` which unwraps promises into a `Sendable` `JSONValue`.
**Call policy (S30).** `TaquitoBridge.signingCalls` names every export that signs, injects or
holds a Ledger session (`kind(of:)` is `.signing` for them); those calls get no deadline and are
never cancelled, whichever entry point they come through, while reads time out (60 s by default)
and discard the context. Swift calls them through `bridge.sign(name, args)`, which refuses a name
not on the list, and `npm test` (`test/signing-exports.cjs`) parses every bridge module with Acorn,
follows references, aliases, imports and re-exports from index.js's public surface, and checks
that exports reaching `signerFor`, `sendApproved`, `signAndInject`, `injectSigned`,
`ledgerSignerFor` or `LedgerSigner` match the native policy exactly (`ledgerAppVersion` is
declared for its device lease alone). esbuild independently checks the full export inventory.
Formatting, comments, regular expressions and template expressions are parsed as JavaScript;
unsupported linkage (including local namespace/default imports, dynamic code/imports, hoisted
`var` bindings and public classes) fails explicitly. This is conservative source reachability,
not an analysis of arbitrary SDK behavior. Promise
callbacks must be attached with `invokeMethod("then", ...)`, never a bare `then.call`, or the
continuation leaks and the caller hangs forever. `TaquitoChainService` uses the bridge for live
data. Numbers from the
bridge or the node go through `JSONValue.intValue` (finite, whole, within 2^53; S20) and
estimates through `TaquitoChainService.estimate(from:)`, so a bad reply is an error, never a
trap. **Logging (S11).** The bridge log (`~/Library/Logs/Signet/bridge.log`, 0600 in a 0700
folder, rotated to `.1` at 5 MB during writes) records fetches as method, host and path only
(query strings carry relay tokens), status and byte count, no bodies; every line goes through
`redactedLine` (long hex runs and base58 keys or signatures replaced, 1 KB cap). `record` is the
only sink: the system log (`NSLog`), `consoleLines` and the file all get the same redacted line,
and the JavaScript console and uncaught-exception handlers go through it too; nothing calls
`NSLog` directly. The SDK's
debug mode and the decrypting relay diagnostics run only when "Verbose dApp log on the next
launch" was armed in Settings > Developer (`DeveloperSettings`, consumed at that launch). Ledger
traces show the APDU header and length only.


## Audit repair boundaries (2026-10-12)

- `BridgeMultisigService.forNetwork` binds chain-backed multisig calls to the complete selected
  network/endpoint and verifies pinned chain identity. Multisig async publication/removal/signing
  also checks a changing context generation, catching same-name node changes and away/back switches.
- Untrusted artwork and dApp networking use `PublicHTTPClient`: the system `/usr/bin/curl` TLS
  client connects only to validated public DNS answers supplied via `--resolve`, retaining hostname
  certificate validation/SNI. User curl configuration, proxies and automatic redirects are disabled.
  Artwork redirects are separately validated/pinned; dApp RPC redirects are refused. Streaming
  byte/time limits and six process-wide slots bound work, including DNS workers awaiting cancellation.
  Configuration files are private and removed on completion. Native user-selected local RPCs remain
  supported through the ordinary bridge session.
- Artwork acquires its slot before DNS/download work, transfers slots directly to waiters, caps its
  queue/candidate count and downsamples with bounded sizes. `JSONBudget` checks HTTP response
  structure/string budgets before JavaScript. `PrivateFile.read` accepts bounded regular files only.
- Ledger sessions have both a JavaScript whole-operation queue and a process-wide native
  `LedgerSessions` lease, so separate bridge contexts cannot interleave device APDUs.
- Purchase navigation/media authority includes the effective HTTPS port (443). Alternate ports
  do not inherit provider trust. Default bridge construction uses in-memory storage and no log
  directory; only the production composition root selects disk stores/logging.
- The 2026-10-16 slop report's follow-up fixes and current evidence are in
  `audit/AI_SLOP_REPORT_20261016.md`. F07 still requires interactive comparison of both menus;
  do not describe that acceptance check as complete. The F23 opt-in synthetic benchmark lives
  in `WalletLockMeasurementTests`; run it with `TEST_RUNNER_SIGNET_LOCK_BENCHMARK=1` and
  `TEST_RUNNER_SIGNET_LOCK_BENCHMARK_OUTPUT=/private/tmp/signet-lock-measurement.json` on the
  xcodebuild test command. It records 80 initialization measurements (1/1,000 aliases; no lock,
  250 ms, one second and timeout; ten repeats). It never reads real wallets.
- The 5 November 2026 audit (`../signet-audit`, three repositories) and its fixes are recorded
  in `audit/AUDIT_20261105.md`: the shielded wallet file's cross-process lock file and matching
  read/write bound, records written before the operator is contacted and kept on an unknown
  outcome (`WalletViewModel.submitShielded`, `ShieldedError.rejected`; `resubmitWithdrawal` /
  `resubmitTransfer` send a kept payload again from the sheets' Submit again), backups after new
  shielded keys, bounded rollup levels, the console boundary's object scrubbing and UUID/byte
  redaction, the dApp reply retry that keeps its pending request, and the plaintext-key and
  plain-HTTP notes in the sheets. `AuditFixTests` covers them.
- `AuditRepairTests` and `BridgeBoundaryRepairTests` cover locking/recovery, current grants,
  persistence, connection pinning, response limits, exact origins, test isolation and native device
  leases. `MultisigContextRepairTests` exercises same-name endpoint and away/back switches.
  `npm test` also runs `test/audit-boundaries.cjs`, substituting SDK/device dependencies only,
  to exercise lifecycle ordering, pre-parser limits, complete Ledger sessions and multisig reveals.
