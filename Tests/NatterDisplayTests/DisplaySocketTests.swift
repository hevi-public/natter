import Foundation
import NatterProtocol
import NatterSupport
import Testing
import Darwin
@testable import NatterDisplay

/// A real `DisplaySocketServer` + `DisplaySocketClient` round trip, in a
/// SHORT temp directory: `sun_path` is 104 bytes on Darwin, and
/// `FileManager.default.temporaryDirectory` on this machine is long enough
/// that a socket there would exercise the wrong code path (the length
/// guard), not the real one. `/private/tmp/nd-<6 random hex>` is always
/// short.
struct DisplaySocketTests {
    /// A fresh short directory, 0700, cleaned up by the caller.
    private func shortTempDirectory() throws -> String {
        let suffix = (0..<6).map { _ in "0123456789abcdef".randomElement()! }
        let directory = "/private/tmp/nd-\(String(suffix))"
        try FileManager.default.createDirectory(
            atPath: directory, withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700])
        return directory
    }

    @Test("a command round-trips from client to server to handler and back")
    func roundTrip() throws {
        let directory = try shortTempDirectory()
        defer { try? FileManager.default.removeItem(atPath: directory) }
        let socketPath = directory + "/d.sock"
        let token = DisplayToken()

        let server = try DisplaySocketServer.bind(path: socketPath, token: token) { command, _ in
            #expect(command == .showDiff(path: "a.swift"))
            return .success(PanelID(rawValue: "p1"))
        }
        defer { server.stop() }

        let client = DisplaySocketClient(socketPath: socketPath, token: token.rawValue)
        let response = client.send(.showDiff(path: "a.swift"))
        #expect(response == .ok(PanelID(rawValue: "p1")))
    }

    @Test("a handler failure comes back as an error response, not a thrown error")
    func handlerFailureBecomesErrorResponse() throws {
        let directory = try shortTempDirectory()
        defer { try? FileManager.default.removeItem(atPath: directory) }
        let socketPath = directory + "/d.sock"
        let token = DisplayToken()

        let server = try DisplaySocketServer.bind(path: socketPath, token: token) { _, _ in
            .failure(.failed("no such file"))
        }
        defer { server.stop() }

        let client = DisplaySocketClient(socketPath: socketPath, token: token.rawValue)
        #expect(client.send(.showDiff(path: nil)) == .error("no such file"))
    }

    @Test("the socket file ends up mode 0600")
    func socketFileIsMode0600() throws {
        let directory = try shortTempDirectory()
        defer { try? FileManager.default.removeItem(atPath: directory) }
        let socketPath = directory + "/d.sock"
        let server = try DisplaySocketServer.bind(path: socketPath, token: DisplayToken()) { _, _ in
            .failure(.failed("unused"))
        }
        defer { server.stop() }

        var info = stat()
        #expect(stat(socketPath, &info) == 0)
        #expect(info.st_mode & 0o777 == 0o600)
    }

    @Test("a request with the wrong token is refused, and the handler is never called", .tags(.security))
    func wrongTokenIsRefusedBeforeTheHandlerRuns() throws {
        let directory = try shortTempDirectory()
        defer { try? FileManager.default.removeItem(atPath: directory) }
        let socketPath = directory + "/d.sock"
        let handlerCalled = LockedBox(false)

        let server = try DisplaySocketServer.bind(path: socketPath, token: DisplayToken()) { _, _ in
            handlerCalled.set(true)
            return .success(PanelID(rawValue: "should-not-happen"))
        }
        defer { server.stop() }

        let client = DisplaySocketClient(socketPath: socketPath, token: "wrong-token-entirely")
        #expect(client.send(.showDiff(path: nil)) == .error("unauthorized"))
        // Give the (never-spawned) handler Task a moment it does not need,
        // so a bug that spawned it anyway would have had time to run.
        Thread.sleep(forTimeInterval: 0.2)
        #expect(!handlerCalled.get())
    }

    /// natter#204: a presentation is answered when its narration ends, by the
    /// second closure, with its result sentence.
    @Test("a presentation round-trips to the presenter and its result sentence comes back")
    func presentRoundTrip() throws {
        let directory = try shortTempDirectory()
        defer { try? FileManager.default.removeItem(atPath: directory) }
        let socketPath = directory + "/d.sock"
        let token = DisplayToken()
        let script = PresentationScript(file: "a.swift", steps: [
            PresentationStep(say: "Here.", lines: LineRange(start: 2, end: 4)),
        ])

        let server = try DisplaySocketServer.bind(
            path: socketPath, token: token,
            handler: { _, _ in .failure(.failed("not a show call")) },
            presenter: { received in
                #expect(received == script)
                return .success("completed: spoke all 1 steps")
            })
        defer { server.stop() }

        let client = DisplaySocketClient(socketPath: socketPath, token: token.rawValue)
        #expect(client.present(script, timeout: 5) == .presented("completed: spoke all 1 steps"))
    }

    /// A presentation is answered when its narration ends, so its call waits
    /// with its own timeout rather than the client's show_diff default: here
    /// the default is 0.5 s and the presenter takes 1 s.
    @Test("a presentation's own timeout outlasts the client's default, so a slow narration still answers")
    func presentUsesItsOwnTimeout() throws {
        let directory = try shortTempDirectory()
        defer { try? FileManager.default.removeItem(atPath: directory) }
        let socketPath = directory + "/d.sock"
        let token = DisplayToken()
        let server = try DisplaySocketServer.bind(
            path: socketPath, token: token,
            handler: { _, _ in
                try? await Task.sleep(for: .seconds(1))
                return .success(PanelID(rawValue: "late"))
            },
            presenter: { _ in
                try? await Task.sleep(for: .seconds(1))
                return .success("completed: spoke all 1 steps")
            })
        defer { server.stop() }

        let client = DisplaySocketClient(socketPath: socketPath, token: token.rawValue, timeout: 0.5)
        let script = PresentationScript(steps: [PresentationStep(say: "Slow.")])
        #expect(client.present(script, timeout: 3) == .presented("completed: spoke all 1 steps"))
        // The control arm: the same wait on the default timeout gives up.
        #expect(client.send(.showDiff(path: nil)) == .error("display unavailable: no response"))
    }

    /// The token check comes before EITHER closure: a presentation with the
    /// wrong token never reaches the presenter, exactly as a show call never
    /// reaches the handler (`wrongTokenIsRefusedBeforeTheHandlerRuns`).
    @Test("a presentation with the wrong token is refused, and the presenter is never called", .tags(.security))
    func wrongTokenIsRefusedBeforeThePresenterRuns() throws {
        let directory = try shortTempDirectory()
        defer { try? FileManager.default.removeItem(atPath: directory) }
        let socketPath = directory + "/d.sock"
        let presenterCalled = LockedBox(false)

        let server = try DisplaySocketServer.bind(
            path: socketPath, token: DisplayToken(),
            handler: { _, _ in .failure(.failed("unused")) },
            presenter: { _ in
                presenterCalled.set(true)
                return .success("should-not-happen")
            })
        defer { server.stop() }

        let client = DisplaySocketClient(socketPath: socketPath, token: "wrong-token-entirely")
        let script = PresentationScript(steps: [PresentationStep(say: "Hi.")])
        #expect(client.present(script, timeout: 5) == .error("unauthorized"))
        Thread.sleep(forTimeInterval: 0.2)
        #expect(!presenterCalled.get())
    }

    @Test("a path 104 bytes or longer is refused before touching the filesystem", .tags(.security))
    func pathTooLongIsRefused() throws {
        let longPath = "/private/tmp/" + String(repeating: "x", count: 100) + ".sock"
        #expect(longPath.utf8.count >= 104)
        #expect(throws: DisplaySocketError.pathTooLong(longPath)) {
            _ = try DisplaySocketServer.bind(path: longPath, token: DisplayToken()) { _, _ in
                .failure(.failed("unused"))
            }
        }
    }

    @Test("binding refuses to remove a regular file at the socket path")
    func refusesToUnlinkARegularFile() throws {
        let directory = try shortTempDirectory()
        defer { try? FileManager.default.removeItem(atPath: directory) }
        let path = directory + "/not-a-socket"
        FileManager.default.createFile(atPath: path, contents: Data("hello".utf8))

        #expect(throws: DisplaySocketError.self) {
            _ = try DisplaySocketServer.bind(path: path, token: DisplayToken()) { _, _ in
                .failure(.failed("unused"))
            }
        }
        // The file must still be there — refused, not removed.
        #expect(FileManager.default.fileExists(atPath: path))
    }

    @Test("a stale socket (nothing listening) is removed and the path can be reused")
    func staleSocketIsRemoved() throws {
        let directory = try shortTempDirectory()
        defer { try? FileManager.default.removeItem(atPath: directory) }
        let path = directory + "/d.sock"

        // Leave a socket file behind with nothing listening on it: bind and
        // listen directly, then close without unlinking — exactly what a
        // crashed previous session would leave.
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        #expect(fd >= 0)
        var address = unixSocketAddress(for: path)
        let addressLength = socklen_t(MemoryLayout<sockaddr_un>.size)
        let bound = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(fd, $0, addressLength) }
        }
        #expect(bound == 0)
        close(fd)   // nothing is listening any more; the file is now stale

        let server = try DisplaySocketServer.bind(path: path, token: DisplayToken()) { _, _ in
            .failure(.failed("unused"))
        }
        defer { server.stop() }
        var info = stat()
        #expect(stat(path, &info) == 0)
        #expect(info.st_mode & 0o777 == 0o600)
    }
}
