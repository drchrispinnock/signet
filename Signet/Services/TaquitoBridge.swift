import Foundation
import JavaScriptCore
import Security

/// Hosts the bundled Taquito script (`taquito-bridge.js`) inside JavaScriptCore and exposes
/// its exported functions to Swift as async calls.
///
/// `JSContext` is not thread-safe, so every touch of the context happens on one serial queue.
/// The polyfills in `TaquitoBridge/src/polyfills.js` call back into the `__signet` native object
/// installed here for timers, HTTP and randomness; those run on the same queue.
///
/// Secret keys enter the JavaScript runtime only for the one operation they sign (Taquito's
/// `InMemorySigner`, see `src/signers.js`) and are not kept there; Ledger keys never leave the
/// device.
final class TaquitoBridge: @unchecked Sendable {
    enum BridgeError: LocalizedError {
        case bundleMissing
        case loadFailed(String)
        case javaScript(String)
        case notAFunction(String)
        case notASigningCall(String)
        case timedOut(String, TimeInterval)
        case responseTooLarge(Int)

        var errorDescription: String? {
            switch self {
            case .bundleMissing: "taquito-bridge.js is missing from the app bundle (check out the TaquitoBridge submodule: `git submodule update --init`)"
            case .loadFailed(let message): "Taquito bridge failed to load: \(message)"
            case .javaScript(let message): message
            case .notAFunction(let name): "TaquitoBridge.\(name) is not a function"
            case .notASigningCall(let name): "TaquitoBridge.\(name) is not declared as a signing call"
            case .timedOut(let name, let seconds): "\(name) did not finish within \(Int(seconds)) seconds."
            case .responseTooLarge(let limit): "The server's reply was larger than \(limit / (1024 * 1024)) MB and was dropped."
            }
        }
    }

    /// The most a single HTTP reply may carry into JavaScript (S19). Blocks fetched while waiting
    /// for an operation are the largest legitimate replies and stay well under this.
    static let maxResponseBytes = 32 * 1024 * 1024

    static let shared = TaquitoBridge()

    private let callGate = BridgeCallGate()
    private let queue = DispatchQueue(label: "org.tezos.signet.taquito-bridge")
    private let session: URLSession
    private var context: JSContext?
    private var loadError: Error?
    private var timers: [Int: DispatchWorkItem] = [:]
    private var fetches: [Int: URLSessionDataTask] = [:]
    private var publicFetches: [Int: Task<Void, Never>] = [:]
    private let requirePublicEndpoints: Bool
    private var contextGeneration = UUID()
    private var ledgerLeases: [Int: (UUID, String)] = [:]
    private var ledgerWaiters: [Int: Task<Void, Never>] = [:]
    private var activeCallID: UUID?
    private var cancelCurrentCall: (() -> Void)?
    private final class Cancellation: @unchecked Sendable {
        let lock = NSLock()
        var cancelled = false
        func cancel() { lock.withLock { cancelled = true } }
        var isCancelled: Bool { lock.withLock { cancelled } }
    }
    /// Per-fetch delegates that stop a reply at `maxResponseBytes`; keyed like `fetches`.
    private var collectors: [Int: ResponseCollector] = [:]

    /// Backing store for the Octez Connect SDK. Set before the first call that loads the bundle.
    var storage: any BridgeStorage {
        get { lock.withLock { _storage } }
        set { lock.withLock { _storage = newValue } }
    }
    private var _storage: any BridgeStorage

    /// Receives JSON events pushed from JavaScript (dApp requests). Called on the bridge queue.
    var eventHandler: (@Sendable (String) -> Void)? {
        get { lock.withLock { _eventHandler } }
        set { lock.withLock { _eventHandler = newValue } }
    }
    private var _eventHandler: (@Sendable (String) -> Void)?
    private let lock = NSLock()

    /// Opens sockets for `NativeWebSocket`; `nil` (the default) refuses every one. Only the
    /// WalletConnect bridge is given one (`WalletConnectSocketPolicy.factory`).
    var webSocketFactory: BridgeWebSocketFactory? {
        get { lock.withLock { _webSocketFactory } }
        set { lock.withLock { _webSocketFactory = newValue } }
    }
    private var _webSocketFactory: BridgeWebSocketFactory?
    /// Open sockets by the JavaScript id; touched on the bridge queue only.
    private var sockets: [Int: any BridgeWebSocket] = [:]
    static let maxSockets = 4

    var operationJournal = OperationJournal()
    private var logURL: URL?
    private let systemLog: @Sendable (String) -> Void
    var configuredLogURL: URL? { lock.withLock { logURL } }
    func configureLog(at url: URL?) {
        lock.withLock {
            try? logHandle?.close()
            logHandle = nil
            logURL = url
            logBytes = 0
        }
    }

    init(session: URLSession = .shared, storage: any BridgeStorage = InMemoryBridgeStorage(), logURL: URL? = nil, requirePublicEndpoints: Bool = false,
         systemLog: @escaping @Sendable (String) -> Void = { NSLog("TaquitoBridge %@", $0) }) {
        self.session = session
        self.requirePublicEndpoints = requirePublicEndpoints
        self._storage = storage
        self.logURL = logURL
        self.systemLog = systemLog
    }

    // MARK: - Public API

    /// What a bridge export may do, which decides how its call is treated (S30): a read gets a
    /// deadline and is cancelled with the caller; a signing call runs to its outcome.
    enum CallKind: Sendable { case read, signing }

    /// Every export that signs, injects or holds a Ledger session. A call to one of these has no
    /// deadline and is never cancelled: abandoning it could lose an operation outcome or release
    /// a device still signing. The bridge declares the same list (`TaquitoBridge/src/signing-calls.json`,
    /// exported as `signingCalls()`): its `npm test` checks the JavaScript against it, and
    /// `TaquitoBridgeTests.nativeSigningPolicyMatchesTheBundle` checks this copy against the bundle.
    static let signingCalls: Set<String> = [
        "sendTransfer", "sendStakingOperation", "sendRawOperation", "sendGovernanceOperation", "sendEtherlinkDeposit", "sendEtherlinkLink", "sendEtherlinkWithdrawal", "sendEvmCall", "sendEtherlinkGovernance", "sendTokenTransfer", "sendShieldDeposit", "sendOutboxExecution", "sendAccountUpgrade", "sendNamedTransaction", "sendInitTza",
        "injectSignedBytes", "multisigOriginate", "multisigSubmit", "multisigSign", "signPayload", "provePossession", "consensusKeyProof", "signAccountUpgrade", "keyringProof",
        "octezConnectExecute", "octezConnectSign", "ledgerGetAddress", "ledgerAppVersion",
    ]

    static func kind(of name: String) -> CallKind { signingCalls.contains(name) ? .signing : .read }

    /// The entry point for a signing or injecting call: `name` must be declared in
    /// `signingCalls`, so a caller cannot sign through a cancellable read by mistake.
    func sign(_ name: String, _ args: [any Sendable] = []) async throws -> JSONValue {
        guard Self.kind(of: name) == .signing else { throw BridgeError.notASigningCall(name) }
        return try await call(name, args)
    }

    /// Calls `TaquitoBridge.<name>(...args)` and awaits the result, unwrapping promises.
    ///
    /// Read/preparation deadlines cancel HTTP work and discard the context before reuse.
    /// Signing, injection and complete Ledger sessions (`signingCalls`) have no generic
    /// deadline, whichever entry point they come through.
    func call(_ name: String, _ args: [any Sendable] = [], timeout: TimeInterval? = nil) async throws -> JSONValue {
        try await callGate.acquire()
        defer { Task { await callGate.release() } }
        try Task.checkCancellation()
        // Hardware approval and any call that can sign/inject must complete with an outcome.
        let signing = Self.kind(of: name) == .signing
        let deadline = signing ? nil : (timeout ?? 60)
        guard args.reduce(0, { $0 + (($1 as? String)?.utf8.count ?? 0) }) <= 2 << 20 else {
            throw BridgeError.javaScript("Bridge arguments exceed the input budget")
        }
        let callID = UUID()
        let cancellation = Cancellation()
        return try await withTaskCancellationHandler {
          try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<JSONValue, Error>) in
            queue.async {
                do {
                    if cancellation.isCancelled { throw CancellationError() }
                    self.activeCallID = callID
                    let context = try self.loadedContext()
                    guard let api = context.objectForKeyedSubscript("TaquitoBridge"),
                          let function = api.objectForKeyedSubscript(name),
                          !function.isUndefined
                    else { throw BridgeError.notAFunction(name) }

                    context.exception = nil
                    guard let result = function.call(withArguments: args) else {
                        throw BridgeError.javaScript("no result from \(name)")
                    }
                    if let exception = context.exception {
                        context.exception = nil
                        throw BridgeError.javaScript(exception.toString())
                    }
                    self.resolve(result, in: context, name: name, timeout: deadline, continuation: continuation)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
          }
        } onCancel: {
            cancellation.cancel()
            // Signing cannot be abandoned after crossing the signing/injection boundary.
            if !signing {
                self.queue.async { if self.activeCallID == callID { self.cancelCurrentCall?() } }
            }
        }
    }

    // MARK: - Promise handling

    private func resolve(_ value: JSValue, in context: JSContext, name: String, timeout: TimeInterval?, continuation: CheckedContinuation<JSONValue, Error>) {
        guard value.isObject, let then = value.objectForKeyedSubscript("then"), !then.isUndefined else {
            continuation.resume(returning: JSONValue(bridged: value.toObject()))
            return
        }
        // Box the continuation so exactly one of the blocks consumes it.
        final class Once: @unchecked Sendable {
            var continuation: CheckedContinuation<JSONValue, Error>?
            init(_ c: CheckedContinuation<JSONValue, Error>) { continuation = c }
        }
        let once = Once(continuation)
        self.cancelCurrentCall = { [weak self] in
            guard let c = once.continuation else { return }
            once.continuation = nil
            self?.cancelCurrentCall = nil
            self?.discardContext()
            c.resume(throwing: CancellationError())
        }
        let onFulfilled: @convention(block) (JSValue?) -> Void = { result in
            guard let c = once.continuation else { return }
            once.continuation = nil
            self.cancelCurrentCall = nil
            c.resume(returning: JSONValue(bridged: result?.toObject()))
        }
        let onRejected: @convention(block) (JSValue?) -> Void = { reason in
            guard let c = once.continuation else { return }
            once.continuation = nil
            self.cancelCurrentCall = nil
            let message = reason?.objectForKeyedSubscript("message")?.toString() ?? reason?.toString() ?? "unknown error"
            c.resume(throwing: BridgeError.javaScript(message))
        }
        context.exception = nil
        // Must be invoked as a method so `this` is the promise; a bare `then.call` throws and
        // would leak the continuation.
        value.invokeMethod("then", withArguments: [
            JSValue(object: onFulfilled, in: context)!,
            JSValue(object: onRejected, in: context)!,
        ])
        if let exception = context.exception, let c = once.continuation {
            once.continuation = nil
            context.exception = nil
            c.resume(throwing: BridgeError.javaScript(exception.toString()))
        }
        if let timeout, once.continuation != nil {
            queue.asyncAfter(deadline: .now() + timeout) { [weak self] in
                guard let c = once.continuation else { return }
                once.continuation = nil
                self?.cancelCurrentCall = nil
                self?.discardContext()
                self?.note("\(name) timed out after \(Int(timeout)) s")
                c.resume(throwing: BridgeError.timedOut(name, timeout))
            }
        }
    }

    private func discardContext() {
        contextGeneration = UUID()
        for waiter in ledgerWaiters.values { waiter.cancel() }
        for lease in ledgerLeases.values { Task { await LedgerSessions.shared.release(id: lease.0, device: lease.1) } }
        ledgerWaiters.removeAll(); ledgerLeases.removeAll()
        for task in fetches.values { task.cancel() }
        for task in publicFetches.values { task.cancel() }
        for timer in timers.values { timer.cancel() }
        fetches.removeAll(); publicFetches.removeAll(); collectors.removeAll(); timers.removeAll()
        for socket in sockets.values { socket.close() }
        sockets.removeAll()
        context = nil
        eventHandler?("{\"kind\":\"stopped\",\"message\":\"The dApp connection timed out; reconnect before signing.\"}")
    }

    // MARK: - Loading

    private func loadedContext() throws -> JSContext {
        dispatchPrecondition(condition: .onQueue(queue))
        if let context { return context }
        if let loadError { throw loadError }
        do {
            let context = try makeContext()
            self.context = context
            return context
        } catch {
            loadError = error
            throw error
        }
    }

    private func makeContext() throws -> JSContext {
        guard let url = Bundle.main.url(forResource: "taquito-bridge", withExtension: "js")
                ?? Bundle(for: TaquitoBridge.self).url(forResource: "taquito-bridge", withExtension: "js")
        else { throw BridgeError.bundleMissing }
        let source = try String(contentsOf: url, encoding: .utf8)

        guard let context = JSContext() else { throw BridgeError.loadFailed("could not create JSContext") }
        var firstException: String?
        context.exceptionHandler = { _, exception in
            if firstException == nil { firstException = exception?.toString() }
        }
        installConsole(in: context)
        installNatives(in: context)

        context.evaluateScript(source, withSourceURL: url)
        if let firstException { throw BridgeError.loadFailed(firstException) }
        guard let api = context.objectForKeyedSubscript("TaquitoBridge"), api.isObject else {
            throw BridgeError.loadFailed("TaquitoBridge global not defined after evaluating bundle")
        }
        // Route later uncaught exceptions to the log instead of silently swallowing them; like
        // every other line they are redacted and capped before any sink sees them (S11).
        context.exceptionHandler = { [weak self] _, exception in
            self?.record("[exception] \(exception?.toString() ?? "?")")
        }
        return context
    }

    /// Last few hundred console lines from JavaScript, newest last. Handy when the system log is
    /// not available (tests, support).
    var consoleLines: [String] { lock.withLock { _consoleLines } }
    private var _consoleLines: [String] = []

    private func installConsole(in context: JSContext) {
        let log: @convention(block) (String, String) -> Void = { [weak self] level, text in
            self?.record("[\(level)] \(text)")
        }
        context.setObject(log, forKeyedSubscript: "__signet_log" as NSString)
        context.evaluateScript("""
        var console = (function () {
          // Objects are never serialised as they are: the dApp SDK hands its transport (whose
          // client holds the communication key pair) and other state to the console, and a
          // key written as decimal bytes carries no prefix the line redactor would catch. So
          // fields whose names say secret are dropped, byte containers become their length,
          // and depth, width and the total number of nodes are capped (S11).
          var SENSITIVE = /secret|private|seed|keypair|key_pair|passphrase|password|mnemonic|^sk$|token/i;
          function isByte(x) { return typeof x === "number" && x >= 0 && x <= 255 && x === (x | 0); }
          function scrub(a, depth, budget) {
            if (a === null || typeof a !== "object") return a;
            if (budget.nodes-- <= 0) return "<…>";
            if (depth > 6) return "<nested>";
            if (a instanceof ArrayBuffer || ArrayBuffer.isView(a)) return "<" + a.byteLength + " bytes>";
            if (Array.isArray(a)) {
              if (a.length >= 16 && a.every(isByte)) return "<" + a.length + " bytes>";
              var items = a.slice(0, 64).map(function (x) { return scrub(x, depth + 1, budget); });
              if (a.length > 64) items.push("<" + (a.length - 64) + " more>");
              return items;
            }
            var keys = Object.keys(a);
            if (keys.length >= 16 && keys.every(function (k) { return /^\\d+$/.test(k); })) return "<" + keys.length + " bytes>";
            var out = {};
            for (var i = 0; i < keys.length; i++) {
              if (i >= 64) { out["…"] = "<" + (keys.length - 64) + " more>"; break; }
              var k = keys[i];
              out[k] = SENSITIVE.test(k) ? "<redacted>" : scrub(a[k], depth + 1, budget);
            }
            return out;
          }
          function fmt(args) { return Array.prototype.map.call(args, function (a) {
            if (a instanceof Error) return a.message + (a.stack ? "\\n" + a.stack : "");
            if (typeof a === "object") { try { return JSON.stringify(scrub(a, 0, { nodes: 2000 })); } catch (e) { return "<object>"; } }
            return String(a);
          }).join(" "); }
          return {
            log: function () { __signet_log("log", fmt(arguments)); },
            info: function () { __signet_log("info", fmt(arguments)); },
            warn: function () { __signet_log("warn", fmt(arguments)); },
            error: function () { __signet_log("error", fmt(arguments)); },
            debug: function () { __signet_log("debug", fmt(arguments)); },
            trace: function () { __signet_log("trace", fmt(arguments)); },
            group: function () { __signet_log("group", fmt(arguments)); },
            groupCollapsed: function () { __signet_log("group", fmt(arguments)); },
            groupEnd: function () {},
            table: function () { __signet_log("table", fmt(arguments)); },
            dir: function () { __signet_log("dir", fmt(arguments)); },
            assert: function (ok) { if (!ok) __signet_log("assert", fmt(Array.prototype.slice.call(arguments, 1))); },
            count: function () {}, countReset: function () {},
            time: function () {}, timeEnd: function () {}, timeLog: function () {},
          };
        })();
        """)
    }

    private func installNatives(in context: JSContext) {
        let native = JSValue(newObjectIn: context)!

        let setTimer: @convention(block) (Int, Double) -> Void = { [weak self] id, ms in
            guard let self else { return }
            let generation = self.contextGeneration
            let work = DispatchWorkItem { [weak self] in
                guard let self, self.contextGeneration == generation, self.timers.removeValue(forKey: id) != nil else { return }
                self.context?.objectForKeyedSubscript("__signet_timerFired")?.call(withArguments: [id])
            }
            self.timers[id] = work
            self.queue.asyncAfter(deadline: .now() + .milliseconds(Int(ms)), execute: work)
        }
        let clearTimer: @convention(block) (Int) -> Void = { [weak self] id in
            self?.timers.removeValue(forKey: id)?.cancel()
        }
        let randomBytes: @convention(block) (Int) -> [UInt8] = { count in
            guard count >= 0, count <= 1 << 20 else { return [] }
            var bytes = [UInt8](repeating: 0, count: max(0, count))
            let status = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
            precondition(status == errSecSuccess, "SecRandomCopyBytes failed")
            return bytes
        }
        let fetch: @convention(block) (Int, String, String, String, JSValue?) -> Void = { [weak self] id, urlString, method, headersJSON, body in
            self?.startFetch(id: id, urlString: urlString, method: method, headersJSON: headersJSON, body: body)
        }
        let cancelFetch: @convention(block) (Int) -> Void = { [weak self] id in
            self?.fetches.removeValue(forKey: id)?.cancel()
            self?.publicFetches.removeValue(forKey: id)?.cancel()
        }

        let operationRead: @convention(block) () -> String = { [weak self] in
            do { return try self?.operationJournal.read() ?? "[]" }
            catch { return "{\"error\":\"Operation recovery storage cannot be read\"}" }
        }
        let operationSave: @convention(block) (String) -> String = { [weak self] json in
            do { guard let self else { return "Bridge unavailable" }; try self.operationJournal.save(json); return "" }
            catch { return "Could not persist the signed operation; nothing was injected" }
        }
        let operationRemove: @convention(block) (String) -> String = { [weak self] hash in
            do { try self?.operationJournal.remove(hash); return "" }
            catch { return "Could not update operation recovery storage" }
        }
        native.setObject(operationRead, forKeyedSubscript: "operationRead" as NSString)
        native.setObject(operationSave, forKeyedSubscript: "operationSave" as NSString)
        native.setObject(operationRemove, forKeyedSubscript: "operationRemove" as NSString)

        let storageGet: @convention(block) (String) -> Any = { [weak self] key in self?.storage.get(key) ?? NSNull() }
        let storageSet: @convention(block) (String, String) -> Void = { [weak self] key, value in self?.storage.set(key, value) }
        let storageDelete: @convention(block) (String) -> Void = { [weak self] key in self?.storage.delete(key) }
        let event: @convention(block) (String) -> Void = { [weak self] json in self?.eventHandler?(json) }
        native.setObject(storageGet, forKeyedSubscript: "storageGet" as NSString)
        native.setObject(storageSet, forKeyedSubscript: "storageSet" as NSString)
        native.setObject(storageDelete, forKeyedSubscript: "storageDelete" as NSString)
        native.setObject(event, forKeyedSubscript: "octezConnectEvent" as NSString)
        native.setObject(event, forKeyedSubscript: "walletConnectEvent" as NSString)
        installWebSockets(in: native)
        native.setObject(setTimer, forKeyedSubscript: "setTimer" as NSString)
        native.setObject(clearTimer, forKeyedSubscript: "clearTimer" as NSString)
        native.setObject(randomBytes, forKeyedSubscript: "randomBytes" as NSString)
        native.setObject(fetch, forKeyedSubscript: "fetch" as NSString)
        native.setObject(cancelFetch, forKeyedSubscript: "cancelFetch" as NSString)

        let ledgerSessionBegin: @convention(block) (Int, String) -> Void = { [weak self] id, device in
            guard let self else { return }
            let generation = self.contextGeneration
            self.ledgerWaiters[id] = Task {
                do {
                    let token = try await LedgerSessions.shared.acquire(device: device)
                    self.queue.async {
                        guard self.contextGeneration == generation else {
                            Task { await LedgerSessions.shared.release(id: token, device: device) }
                            return
                        }
                        self.ledgerWaiters[id] = nil
                        self.ledgerLeases[id] = (token, device)
                        self.context?.objectForKeyedSubscript("__signet_ledgerSessionReady")?.call(withArguments: [id, NSNull()])
                    }
                } catch {
                    let message = error.localizedDescription
                    self.queue.async {
                        guard self.contextGeneration == generation else { return }
                        self.ledgerWaiters[id] = nil
                        self.context?.objectForKeyedSubscript("__signet_ledgerSessionReady")?.call(withArguments: [id, message])
                    }
                }
            }
        }
        let ledgerSessionEnd: @convention(block) (Int) -> Void = { [weak self] id in
            guard let lease = self?.ledgerLeases.removeValue(forKey: id) else { return }
            Task { await LedgerSessions.shared.release(id: lease.0, device: lease.1) }
        }
        native.setObject(ledgerSessionBegin, forKeyedSubscript: "ledgerSessionBegin" as NSString)
        native.setObject(ledgerSessionEnd, forKeyedSubscript: "ledgerSessionEnd" as NSString)

        // Ledger: USB HID is native (LedgerHID); the bridge's Transport subclass calls these.
        let ledgerDevices: @convention(block) () -> String = {
            let list = LedgerHID.shared.devices().map { ["id": $0.id, "name": $0.name, "model": $0.model, "productID": $0.productID] as [String: Any] }
            return (try? JSONSerialization.data(withJSONObject: list)).flatMap { String(data: $0, encoding: .utf8) } ?? "[]"
        }
        let ledgerExchange: @convention(block) (Int, String, String, Double) -> Void = { [weak self] id, deviceID, apduHex, timeoutMs in
            guard let self else { return }
            self.trace("ledger #\(id) → \(apduHex.prefix(8)) \(apduHex.count / 2) bytes")
            LedgerHID.shared.exchange(deviceID: deviceID, apdu: Self.bytes(fromHex: apduHex), timeout: timeoutMs / 1000, completionQueue: self.queue) { [weak self] result in
                guard let self else { return }
                switch result {
                case .success(let bytes):
                    let hex = bytes.map { String(format: "%02x", $0) }.joined()
                    self.trace("ledger #\(id) ← \(hex.suffix(4))")
                    self.context?.objectForKeyedSubscript("__signet_ledgerDone")?.call(withArguments: [id, hex, NSNull()])
                case .failure(let error):
                    self.trace("ledger #\(id) ← \(error.localizedDescription)")
                    self.context?.objectForKeyedSubscript("__signet_ledgerDone")?.call(withArguments: [id, "", error.localizedDescription])
                }
            }
        }
        native.setObject(ledgerDevices, forKeyedSubscript: "ledgerDevices" as NSString)
        native.setObject(ledgerExchange, forKeyedSubscript: "ledgerExchange" as NSString)

        // AirGap Vault: the bridge's signer hands over the forged operation; the user carries
        // it to the phone and back by QR codes (`AirGapSigning`), and the checked 64-byte
        // signature, or why there is none, goes back to `__signet_airgapDone`.
        let airgapSign: @convention(block) (Int, String) -> Void = { [weak self] id, json in
            guard let self else { return }
            let generation = self.contextGeneration
            self.trace("airgap #\(id) sign request")
            Task { @MainActor in
                let reply: (String, String?)
                do { reply = (Hex.encode(try await AirGapSigning.shared.sign(requestJSON: json)), nil) }
                catch { reply = ("", error.localizedDescription) }
                self.queue.async {
                    guard self.contextGeneration == generation else { return }
                    self.trace("airgap #\(id) \(reply.1 == nil ? "signed" : "not signed")")
                    self.context?.objectForKeyedSubscript("__signet_airgapDone")?.call(withArguments: [id, reply.0, reply.1 ?? NSNull()])
                }
            }
        }
        native.setObject(airgapSign, forKeyedSubscript: "airgapSign" as NSString)

        // Remote signers: the bridge's remote signer names the signer, the key and the bytes;
        // Swift does the HTTP or socket exchange (`RemoteSignerClient`) and hands back the
        // signature as given, which the bridge checks against the account's key.
        let remoteSign: @convention(block) (Int, String) -> Void = { [weak self] id, json in
            guard let self else { return }
            let generation = self.contextGeneration
            self.trace("remote signer #\(id) request")
            Task {
                let reply: (String, String?)
                do { reply = (try await RemoteSigners.answer(requestJSON: json), nil) }
                catch { reply = ("", error.localizedDescription) }
                self.queue.async {
                    guard self.contextGeneration == generation else { return }
                    self.trace("remote signer #\(id) \(reply.1 == nil ? "answered" : "failed")")
                    self.context?.objectForKeyedSubscript("__signet_remoteDone")?.call(withArguments: [id, reply.0, reply.1 ?? NSNull()])
                }
            }
        }
        native.setObject(remoteSign, forKeyedSubscript: "remoteSign" as NSString)
        context.setObject(native, forKeyedSubscript: "__signet" as NSString)
    }

    private static func bytes(fromHex hex: String) -> [UInt8] {
        var bytes: [UInt8] = []
        var index = hex.startIndex
        while index < hex.endIndex, let next = hex.index(index, offsetBy: 2, limitedBy: hex.endIndex) {
            if let byte = UInt8(hex[index..<next], radix: 16) { bytes.append(byte) }
            index = next
        }
        return bytes
    }

    // MARK: - fetch

    /// Collects a reply as it streams and cancels the task once it passes the size limit (S19),
    /// so an oversized or endless body never reaches JavaScript or memory.
    private final class ResponseCollector: NSObject, URLSessionDataDelegate, @unchecked Sendable {
        let limit: Int
        var data = Data()
        var overflowed = false
        let completion: (Data?, URLResponse?, Error?, Bool) -> Void

        init(limit: Int, completion: @escaping (Data?, URLResponse?, Error?, Bool) -> Void) {
            self.limit = limit
            self.completion = completion
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive chunk: Data) {
            data.append(chunk)
            if data.count > limit {
                overflowed = true
                data = Data()
                dataTask.cancel()
            }
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            completion(overflowed ? nil : data, task.response, error, overflowed)
        }
    }

    /// `__signet.websocketOpen/Send/Close`; events come back on the bridge queue through
    /// `__signet_websocketEvent(id, kind, data)`, and only to the context that opened the socket.
    private func installWebSockets(in native: JSValue) {
        let open: @convention(block) (Int, String) -> Void = { [weak self] id, urlString in
            guard let self else { return }
            let generation = self.contextGeneration
            let deliver: @Sendable (BridgeWebSocketEvent) -> Void = { [weak self] event in
                guard let self else { return }
                self.queue.async {
                    guard self.contextGeneration == generation, self.sockets[id] != nil else { return }
                    let (kind, data): (String, String) = switch event {
                    case .open: ("open", "")
                    case .message(let text): ("message", text)
                    case .closed(let reason): ("close", reason)
                    }
                    if case .closed = event { self.sockets.removeValue(forKey: id) }
                    self.context?.objectForKeyedSubscript("__signet_websocketEvent")?.call(withArguments: [id, kind, data])
                }
            }
            guard self.sockets.count < Self.maxSockets, let url = URL(string: urlString),
                  let socket = self.webSocketFactory?(url, deliver) else {
                self.trace("websocket refused \(Self.redacted(urlString))")
                self.queue.async { [weak self] in
                    guard let self, self.contextGeneration == generation else { return }
                    self.context?.objectForKeyedSubscript("__signet_websocketEvent")?.call(withArguments: [id, "close", "refused"])
                }
                return
            }
            self.trace("websocket open \(Self.redacted(urlString))")
            self.sockets[id] = socket
        }
        let send: @convention(block) (Int, String) -> Void = { [weak self] id, text in self?.sockets[id]?.send(text) }
        let close: @convention(block) (Int) -> Void = { [weak self] id in self?.sockets.removeValue(forKey: id)?.close() }
        native.setObject(open, forKeyedSubscript: "websocketOpen" as NSString)
        native.setObject(send, forKeyedSubscript: "websocketSend" as NSString)
        native.setObject(close, forKeyedSubscript: "websocketClose" as NSString)
    }

    private func startFetch(id: Int, urlString: String, method: String, headersJSON: String, body: JSValue?) {
        dispatchPrecondition(condition: .onQueue(queue))
        trace("fetch #\(id) \(method) \(Self.redacted(urlString))")
        guard let url = URL(string: urlString) else {
            finishFetch(id: id, error: "Invalid URL")
            return
        }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.timeoutInterval = 60
        if let data = headersJSON.data(using: .utf8),
           let headers = try? JSONSerialization.jsonObject(with: data) as? [String: String] {
            for (key, value) in headers { request.setValue(value, forHTTPHeaderField: key) }
        }
        if let body, !body.isNull, !body.isUndefined {
            request.httpBody = body.toString().data(using: .utf8)
        }

        guard fetches.count + publicFetches.count < 32 else {
            finishFetch(id: id, error: "Too many active bridge HTTP requests")
            return
        }
        let generation = contextGeneration
        if requirePublicEndpoints {
            let request = request
            publicFetches[id] = Task {
                do {
                    let reply = try await PublicHTTPClient.data(for: request, limit: Self.maxResponseBytes)
                    self.queue.async {
                        guard self.contextGeneration == generation, self.publicFetches.removeValue(forKey: id) != nil else { return }
                        guard JSONBudget.accepts(reply.data) else {
                            self.finishFetch(id: id, error: "The server's reply exceeds the JSON parsing budget")
                            return
                        }
                        let headers = (try? JSONSerialization.data(withJSONObject: reply.headers)).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
                        self.finishFetch(id: id, status: reply.status, statusText: "", headersJSON: headers, body: String(decoding: reply.data, as: UTF8.self))
                    }
                } catch {
                    let message = error.localizedDescription
                    self.queue.async {
                        guard self.contextGeneration == generation, self.publicFetches.removeValue(forKey: id) != nil else { return }
                        self.finishFetch(id: id, error: message)
                    }
                }
            }
            return
        }

        let collector = ResponseCollector(limit: Self.maxResponseBytes) { [weak self] data, response, error, overflowed in
            guard let self else { return }
            self.queue.async {
                guard self.contextGeneration == generation else { return }
                self.collectors.removeValue(forKey: id)
                guard self.fetches.removeValue(forKey: id) != nil else { return } // cancelled
                if overflowed {
                    self.finishFetch(id: id, error: BridgeError.responseTooLarge(Self.maxResponseBytes).localizedDescription)
                    return
                }
                if let error {
                    self.finishFetch(id: id, error: error.localizedDescription)
                    return
                }
                if let data, !JSONBudget.accepts(data) {
                    self.finishFetch(id: id, error: "The server's reply exceeds the JSON parsing budget")
                    return
                }
                let http = response as? HTTPURLResponse
                let status = http?.statusCode ?? 200
                let headerPairs = (http?.allHeaderFields ?? [:]).reduce(into: [String: String]()) { acc, pair in
                    acc[String(describing: pair.key).lowercased()] = String(describing: pair.value)
                }
                let headersJSON = (try? JSONSerialization.data(withJSONObject: headerPairs)).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
                let text = data.flatMap { String(data: $0, encoding: .utf8) } ?? ""
                self.finishFetch(id: id, status: status, statusText: HTTPURLResponse.localizedString(forStatusCode: status), headersJSON: headersJSON, body: text)
            }
        }
        let task = session.dataTask(with: request)
        task.delegate = collector
        collectors[id] = collector
        fetches[id] = task
        task.resume()
    }

    /// A URL as it may appear in the log: scheme, host and path only. Query strings and
    /// fragments can carry tokens (the relay's sync endpoint does) and are dropped (S11).
    static func redacted(_ urlString: String) -> String {
        guard let url = URL(string: urlString), let host = url.host() else { return "<url>" }
        var path = url.path(percentEncoded: true)
        if path.count > 80 { path = String(path.prefix(80)) + "…" }
        return "\(url.scheme ?? "")://\(host)\(path)"
    }

    /// A log line with anything that could be a secret or private content kept out: at most
    /// `maxLineLength` characters; hex or base58 runs long enough to be keys, signatures or
    /// payloads replaced by their length; UUIDs cut to their first group (the dApp SDK derives
    /// a replacement communication key from a UUID seed it prints when the relay account is
    /// deactivated, and message ids are UUIDs too, so the stub keeps lines tellable apart);
    /// and runs of decimal bytes, how a key serialises as an object or array, replaced by
    /// their count (S11).
    static let maxLineLength = 1024
    static func redactedLine(_ line: String) -> String {
        var text = line.replacing(/[0-9a-fA-F]{48,}/) { "<\($0.output.count) hex chars>" }
        text = text.replacing(/\b(edsk|edesk|spsk|spesk|p2sk|p2esk|BLsk|BLesk|mdsk|mdesk|edsig|spsig1|p2sig|BLsig|mdsig|sig)[1-9A-HJ-NP-Za-km-z]{20,}/) { "\($0.output.1)<redacted>" }
        text = text.replacing(/\b([0-9a-fA-F]{8})-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}\b/) { "<uuid \($0.output.1)…>" }
        text = text.replacing(/\{(?:\s*"\d+"\s*:\s*\d{1,3}\s*,){15,}\s*"\d+"\s*:\s*\d{1,3}\s*\}/) { "<\($0.output.split(separator: ":").count - 1) bytes>" }
        text = text.replacing(/\[(?:\s*\d{1,3}\s*,){15,}\s*\d{1,3}\s*\]/) { "<\($0.output.split(separator: ",").count) bytes>" }
        if text.count > maxLineLength { text = String(text.prefix(maxLineLength)) + "…" }
        return text
    }

    /// Appends a line to `consoleLines` from Swift (fetch tracing).
    private func trace(_ line: String) {
        record("[host] \(line)")
    }

    /// Lets Swift code leave a line in the bridge log next to the JavaScript traffic.
    func note(_ line: String) {
        record("[app] \(line)")
    }

    /// Rolling log of bridge activity for support: `~/Library/Logs/Signet/bridge.log`, readable
    /// by this user only, rotated to `bridge.log.1` once it passes `maxLogBytes` (S11).
    static let logFileURL: URL = {
        let dir = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Logs/Signet", isDirectory: true)
        return dir.appendingPathComponent("bridge.log")
    }()
    static let maxLogBytes = 5_000_000
    private var logHandle: FileHandle?
    private var logBytes = 0

    private func openLog() -> FileHandle? {
        guard let url = logURL else { return nil }
        guard (try? PrivateFile.hardenDirectory(url.deletingLastPathComponent())) != nil else { return nil }
        let fd = open(url.path, O_WRONLY | O_CREAT | O_APPEND | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { return nil }
        fchmod(fd, 0o600)
        logBytes = Int((try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0)
        return FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    }

    private func rotateLogIfNeeded() {
        guard logBytes > Self.maxLogBytes else { return }
        try? logHandle?.close()
        logHandle = nil
        guard let url = logURL else { return }
        try? FileManager.default.removeItem(at: url.appendingPathExtension("1"))
        try? FileManager.default.moveItem(at: url, to: url.appendingPathExtension("1"))
        logBytes = 0
    }

    private static let stamp: DateFormatter = {
        let f = DateFormatter(); f.dateFormat = "HH:mm:ss.SSS"; return f
    }()

    /// The one way a line reaches any sink: the system log, `consoleLines` and the bridge
    /// file all get the same redacted, capped text (S11). Nothing calls `NSLog` directly.
    private func record(_ rawLine: String) {
        let line = Self.redactedLine(rawLine)
        systemLog(line)
        lock.withLock {
            _consoleLines.append(line)
            if _consoleLines.count > 300 { _consoleLines.removeFirst(_consoleLines.count - 300) }
            rotateLogIfNeeded()
            if logHandle == nil { logHandle = openLog() }
            if let data = "\(Self.stamp.string(from: Date())) \(line)\n".data(using: .utf8) {
                try? logHandle?.write(contentsOf: data)
                logBytes += data.count
            }
        }
    }

    private func finishFetch(id: Int, status: Int = 0, statusText: String = "", headersJSON: String = "{}", body: String = "", error: String? = nil) {
        trace("fetch #\(id) ← \(error ?? "\(status) \(body.utf8.count) bytes")")
        context?.objectForKeyedSubscript("__signet_fetchDone")?.call(withArguments: [
            id, status, statusText, headersJSON, body, error ?? NSNull(),
        ])
    }
}
