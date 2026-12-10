import Darwin
import Foundation
@testable import NatterCanvas
import Testing

/// The test listeners in `CanvasTestListeners.swift`, driven by raw sockets
/// with no WebKit, so a failure here means the listener itself is wrong and
/// not the page under test.
@Suite(.serialized, .timeLimit(.minutes(1)))
struct CanvasTestListenerTests {
    @Test("a raw GET written to the TCP listener is recorded by its path")
    func tcpRecordsRequestPath() async throws {
        let listener = try TestListener()
        defer { listener.stop() }
        let client = socket(AF_INET, SOCK_STREAM, 0)
        try #require(client >= 0)
        defer { close(client) }
        let address = loopbackAddress(port: listener.port)
        let connected = withUnsafePointer(to: address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(client, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        try #require(connected == 0)
        let request = Array("GET /probe HTTP/1.1\r\n\r\n".utf8)
        let sent = request.withUnsafeBytes { send(client, $0.baseAddress, request.count, 0) }
        try #require(sent == request.count)
        #expect(await CanvasTest.until { listener.paths().contains("/probe") })
        #expect(listener.paths() == ["/probe"])
        #expect(listener.connections == 1)
    }

    @Test("a raw datagram sent to the UDP listener is counted")
    func udpCountsDatagrams() async throws {
        let listener = try TestUDPListener()
        defer { listener.stop() }
        let client = socket(AF_INET, SOCK_DGRAM, 0)
        try #require(client >= 0)
        defer { close(client) }
        let address = loopbackAddress(port: listener.port)
        let payload: [UInt8] = [0x00, 0x01, 0x00, 0x00]
        let sent = payload.withUnsafeBytes { bytes in
            withUnsafePointer(to: address) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    sendto(client, bytes.baseAddress, payload.count, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
        }
        try #require(sent == payload.count)
        #expect(await CanvasTest.until { listener.datagrams >= 1 })
        #expect(listener.datagrams >= 1)
    }
}

/// The 127.0.0.1 address on `port`, in network byte order.
private func loopbackAddress(port: UInt16) -> sockaddr_in {
    var address = sockaddr_in()
    address.sin_family = sa_family_t(AF_INET)
    address.sin_port = port.bigEndian
    address.sin_addr.s_addr = inet_addr("127.0.0.1")
    return address
}
