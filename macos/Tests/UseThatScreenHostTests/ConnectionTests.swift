import Foundation
@preconcurrency import Network
import UseThatScreenProtocol
import XCTest
@preconcurrency @testable import UseThatScreenHost

final class ConnectionTests: XCTestCase {
    func testClosingBlockedWriteIsBounded() throws {
        let queue = DispatchQueue(label: "test.connection")
        let ready = expectation(description: "listener ready")
        let closed = expectation(description: "connection cancelled despite blocked peer")
        let listener = try NWListener(using: .tcp, on: .any)
        var peer: NWConnection?
        listener.newConnectionHandler = {
            peer = $0
            // Deliberately never receive: exhaust the socket's write buffer.
            $0.start(queue: queue)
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
            peer?.cancel()
            listener.cancel()
        }
    }
}
