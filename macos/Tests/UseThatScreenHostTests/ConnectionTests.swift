import Foundation
import os
@preconcurrency import Network
import UseThatScreenProtocol
import XCTest
@preconcurrency @testable import UseThatScreenHost

final class ConnectionTests: XCTestCase {
    func testClosedSessionReleasesCallbackCapturingIt() {
        let closed = expectation(description: "final state delivered")
        weak var remaining: HostSession?
        do {
            let session = HostSession(endpoint: .hostPort(host: "127.0.0.1", port: 5900), store: PairingStore())
            remaining = session
            session.onStateChange = { [session] state in
                guard case .closed = state else { return }
                withExtendedLifetime(session) {
                    DispatchQueue.main.async { closed.fulfill() }
                }
            }
            session.stop()
        }
        wait(for: [closed], timeout: 3)
        XCTAssertNil(remaining)
    }

    func testClosingBlockedWriteIsBounded() throws {
        let queue = DispatchQueue(label: "test.connection")
        let ready = expectation(description: "listener ready")
        let closed = expectation(description: "connection cancelled despite blocked peer")
        let listener = try NWListener(using: .tcp, on: .any)
        let peer = OSAllocatedUnfairLock<NWConnection?>(initialState: nil)
        listener.newConnectionHandler = { incoming in
            peer.withLock { $0 = incoming }
            // Deliberately never receive: exhaust the socket's write buffer.
            incoming.start(queue: queue)
        }
        listener.stateUpdateHandler = { if case .ready = $0 { ready.fulfill() } }
        listener.start(queue: queue)
        wait(for: [ready], timeout: 5)
        let port = try XCTUnwrap(listener.port)
        let connection = UseThatScreenConnection(endpoint: .hostPort(host: "127.0.0.1", port: port), queue: queue)
        connection.onReady = {
            let frame = Frame(.video, MessageType.videoFrame, Data(count: 4 * 1024 * 1024))
            for _ in 0..<32 { connection.send(frame) }
            connection.closeAfterDrain()
            connection.closeAfterDrain()
        }
        connection.onClose = { _ in closed.fulfill() }
        queue.async { connection.start() }
        wait(for: [closed], timeout: 4)
        queue.sync {
            connection.close()
            peer.withLock { $0 }?.cancel()
            listener.cancel()
        }
    }
}
