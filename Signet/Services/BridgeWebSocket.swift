import Foundation

/// What a socket opened for the bridge reports back. Text frames only: the WalletConnect relay
/// speaks JSON-RPC.
enum BridgeWebSocketEvent: Sendable, Equatable {
    case open
    case message(String)
    case closed(String)
}

/// A socket the bridge's `NativeWebSocket` drives (`__signet.websocketOpen/Send/Close`).
protocol BridgeWebSocket: AnyObject, Sendable {
    func send(_ text: String)
    func close()
}

/// Opens a socket for the bridge, or refuses (`nil`). The bridge has none unless it is given
/// one, so only the WalletConnect bridge can open sockets, and only where its factory allows.
typealias BridgeWebSocketFactory = @Sendable (URL, @escaping @Sendable (BridgeWebSocketEvent) -> Void) -> (any BridgeWebSocket)?

enum WalletConnectSocketPolicy {
    /// The WalletConnect relay and nothing else: `wss://relay.walletconnect.org`, default port.
    static func allows(_ url: URL) -> Bool {
        url.scheme == "wss" && url.host?.lowercased() == "relay.walletconnect.org" && (url.port == nil || url.port == 443) && url.user == nil
    }

    static let factory: BridgeWebSocketFactory = { url, events in
        guard allows(url) else { return nil }
        return URLSessionBridgeWebSocket(url: url, events: events)
    }
}

/// `URLSessionWebSocketTask` as a bridge socket: reports open, each text frame (at most 1 MB) and
/// the close, once.
final class URLSessionBridgeWebSocket: NSObject, BridgeWebSocket, URLSessionWebSocketDelegate, @unchecked Sendable {
    static let maximumMessageSize = 1 << 20

    private let lock = NSLock()
    private let events: @Sendable (BridgeWebSocketEvent) -> Void
    private var session: URLSession?
    private var task: URLSessionWebSocketTask?
    private var finished = false

    init(url: URL, events: @escaping @Sendable (BridgeWebSocketEvent) -> Void) {
        self.events = events
        super.init()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 30
        let session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
        let task = session.webSocketTask(with: url)
        task.maximumMessageSize = Self.maximumMessageSize
        self.session = session
        self.task = task
        task.resume()
        receive()
    }

    func send(_ text: String) {
        let task = lock.withLock { self.task }
        task?.send(.string(text)) { [weak self] error in if error != nil { self?.finish("send failed") } }
    }

    func close() {
        let task = lock.withLock { () -> URLSessionWebSocketTask? in
            finished = true
            defer { self.task = nil }
            return self.task
        }
        task?.cancel(with: .normalClosure, reason: nil)
        lock.withLock { session }?.invalidateAndCancel()
    }

    private func receive() {
        let task = lock.withLock { self.task }
        task?.receive { [weak self] result in
            guard let self else { return }
            switch result {
            case .success(.string(let text)):
                if !lock.withLock({ finished }) { events(.message(text)) }
                receive()
            case .success:
                receive()   // binary frames mean nothing here
            case .failure:
                finish("closed")
            }
        }
    }

    private func finish(_ reason: String) {
        let first = lock.withLock { () -> Bool in
            defer { finished = true }
            return !finished
        }
        guard first else { return }
        events(.closed(reason))
        close()
    }

    func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask, didOpenWithProtocol protocol: String?) {
        if !lock.withLock({ finished }) { events(.open) }
    }

    func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask, didCloseWith closeCode: URLSessionWebSocketTask.CloseCode, reason: Data?) {
        finish("closed")
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        finish("closed")
    }
}
