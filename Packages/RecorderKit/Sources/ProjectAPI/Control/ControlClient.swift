// SPDX-License-Identifier: GPL-3.0-or-later
import Darwin
import Dispatch
import Foundation
import Synchronization

/// The command line's end of the control socket (plan 4b decision 19): one request, one answer, over a connection of its
/// own. It talks only to a server of this user (`getpeereid`), and never waits on a thread of Swift's cooperative pool.
public enum ControlClient {
    /// The most bytes of an answer, its `\n` included: 4 MiB.
    public static let maxResponseBytes = 4 << 20

    /// Sends `request` to the server at `path` and waits for its answer, `timeout` at most from the connection on.
    /// Cancelling the task stops the wait at once: the connection is shut down (the app may have taken the request), and
    /// the call throws `timedOut`; cancelled before it connects, nothing is sent.
    /// - Throws: `pathTooLong`; `noServer` when nobody listens there nor holds its lock (nothing was sent); `timedOut`
    ///   (also for a server too busy to take the connection in time, and for a cancelled task); `system` (`EBADMSG`
    ///   for an answer that is not one, `EMSGSIZE` for a request longer than `ControlServer.maxRequestBytes`, `EPERM` for
    ///   a server of another user, `ECONNRESET` for one that closed without answering).
    public static func send(
        _ request: ControlRequest, to path: URL, timeout: Duration
    ) async throws(ControlSocketError) -> ControlResponse {
        guard let address = ControlWire.address(path.path) else { throw .pathTooLong }
        let lockPath = ControlWire.lockPath(for: path)
        let line: Data
        do {
            line = try ControlWire.line(request)
        } catch {
            throw .system(EINVAL)
        }
        guard line.count <= ControlServer.maxRequestBytes else { throw .system(EMSGSIZE) }
        let call = Call()
        let result = await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Result<ControlResponse, ControlSocketError>, Never>) in
                DispatchQueue.global(qos: .userInitiated).async {
                    continuation.resume(returning: Result { () throws(ControlSocketError) -> ControlResponse in
                        try exchange(line, with: address, lockPath: lockPath, timeout: timeout, call: call)
                    })
                }
            }
        } onCancel: {
            call.cancel()
        }
        return try result.get()
    }

    /// The connection, the request and the answer, blocking. A cancelled call fails as `timedOut`, whatever its socket
    /// shut down under it made it fail with.
    private static func exchange(
        _ line: Data, with address: sockaddr_un, lockPath: String, timeout: Duration, call: Call
    ) throws(ControlSocketError) -> ControlResponse {
        do throws(ControlSocketError) {
            let deadline = ContinuousClock.now + timeout
            let fd = try connected(to: address, lockPath: lockPath, deadline: deadline, call: call)
            defer { call.close(fd) }
            return try talk(line, on: fd, timeout: timeout, deadline: deadline)
        } catch {
            throw call.isCancelled ? .timedOut : error
        }
    }

    /// The request and its answer on `fd`, connected.
    private static func talk(
        _ line: Data, on fd: Int32, timeout: Duration, deadline: ContinuousClock.Instant
    ) throws(ControlSocketError) -> ControlResponse {
        var uid = uid_t(), gid = gid_t()
        guard getpeereid(fd, &uid, &gid) == 0 else { throw .system(errno) }
        guard uid == geteuid() else { throw .system(EPERM) }
        ControlWire.setSendTimeout(fd, timeout)
        guard ControlWire.writeAll(fd, line) else {
            switch errno {
            case EAGAIN, EWOULDBLOCK: throw .timedOut
            // The server closed the connection before taking the request (a peer it refuses).
            case EPIPE: throw .system(ECONNRESET)
            case let code: throw .system(code)
            }
        }
        switch ControlWire.readLine(fd, limit: maxResponseBytes, deadline: deadline) {
        case let .success(answer):
            do {
                return try ControlWire.decode(ControlResponse.self, from: answer)
            } catch {
                throw .system(EBADMSG)
            }
        case .failure(.timedOut): throw .timedOut
        case .failure(.tooLong): throw .system(EMSGSIZE)
        case .failure(.closed): throw .system(ECONNRESET)
        case let .failure(.failed(code)): throw .system(code)
        }
    }

    /// A connection to the server at `address`, held by `call` (closed with `call.close`). Refused, or with no socket
    /// there, while a server holds the path's lock (`ControlWire.isServing`): it is busy (its queue of connections is
    /// full) or starting, and it is tried again until `deadline`; without the lock, nobody listens: `noServer`. A
    /// cancelled call connects no more.
    private static func connected(
        to address: sockaddr_un, lockPath: String, deadline: ContinuousClock.Instant, call: Call
    ) throws(ControlSocketError) -> Int32 {
        while true {
            let fd = try ControlWire.socket()
            guard call.hold(fd) else {
                close(fd)
                throw .timedOut
            }
            guard let code = ControlWire.connect(fd, to: address) else {
                // A cancel while it connected shut down a socket not connected yet, which did nothing.
                guard !call.isCancelled else {
                    call.close(fd)
                    throw .timedOut
                }
                return fd
            }
            call.close(fd)
            switch code {
            case ENOENT, ECONNREFUSED:
                guard ControlWire.isServing(lockPath: lockPath) else { throw .noServer }
                guard ContinuousClock.now < deadline else { throw .timedOut }
                usleep(20_000)
            case ENOTSOCK: throw .notASocket
            default: throw .system(code)
            }
        }
    }

    /// A call's socket, shut down when its task is cancelled so that a blocked connection, write or read returns at once.
    private final class Call: Sendable {
        private struct State {
            var fd: Int32 = -1
            var cancelled = false
        }

        private let state = Mutex(State())

        var isCancelled: Bool { state.withLock { $0.cancelled } }

        /// Holds `fd`, to shut it down on a cancel; `false`, and not held, once cancelled.
        func hold(_ fd: Int32) -> Bool {
            state.withLock { state in
                guard !state.cancelled else { return false }
                state.fd = fd
                return true
            }
        }

        /// Lets go of `fd` and closes it: a cancel never shuts down a number that may be another file's by then.
        func close(_ fd: Int32) {
            state.withLock { state in
                if state.fd == fd { state.fd = -1 }
            }
            Darwin.close(fd)
        }

        func cancel() {
            state.withLock { state in
                state.cancelled = true
                if state.fd >= 0 { _ = shutdown(state.fd, SHUT_RDWR) }
            }
        }
    }
}
