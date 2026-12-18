import CoreFoundation
import Darwin
import Foundation

public struct MCPError: Error, CustomStringConvertible, Sendable, Equatable {
    public let description: String
    public var httpStatusCode: Int?

    public init(description: String, httpStatusCode: Int? = nil) {
        self.description = description
        self.httpStatusCode = httpStatusCode
    }
}

/// A timeout bounds how long a server can send, not how much the client can retain during that time.
/// Apply the same byte ceiling to a stdio message, an SSE event, and an HTTP response body.
public enum MCPResponseLimits {
    public static let maximumBytes = 16 << 20
    public static func exceeded(_ bytes: Int) -> MCPError {
        MCPError(description: "MCP response exceeds the \(bytes.formatted())-byte read limit; the check is incomplete")
    }
}

/// JSON payload wrapper that can cross task boundaries (the dictionary is never mutated after creation).
public struct JSONBox: @unchecked Sendable {
    public let value: [String: Any]
    public init(value: [String: Any]) { self.value = value }
}

public enum JSONRPC {
    /// Whether a message is a reply to something the client sent, rather than the server's own request.
    ///
    /// A server can send `ping`, `roots/list`, `sampling/createMessage`, or `elicitation/create` carrying
    /// an `id` from its own counter that collides with the client's pending request ID. JSON-RPC 2.0 draws
    /// the line cleanly: a request or notification names a `method`, and a response never does.
    public static func isResponse(_ message: [String: Any]) -> Bool { message["method"] == nil }

    /// The client sends integer IDs. Foundation bridges JSON `true` to `Int(1)`, which is not a reply to id 1.
    public static func responseID(_ message: [String: Any]) -> Int? {
        guard isResponse(message), let number = message["id"] as? NSNumber,
              CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        return number as? Int
    }

    /// Whether a message is a JSON-RPC error response with a missing or `null` request ID.
    public static func isNullIDError(_ message: [String: Any]) -> Bool {
        isResponse(message)
            && (message["id"] == nil || message["id"] is NSNull)
            && message["error"] is [String: Any]
    }

    /// Replies to server-initiated liveness probes (`ping`) and returns JSON-RPC `-32601` for unsupported
    /// server requests while preserving the server's own ID namespace.
    public static func serverReply(_ message: [String: Any], clientName: String = "MCPTare") -> [String: Any]? {
        guard message["jsonrpc"] as? String == "2.0", let method = message["method"] as? String,
              let id = message["id"] else { return nil }
        if !(id is String) {
            guard let number = id as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
                  number.doubleValue.isFinite, number.doubleValue.rounded(.towardZero) == number.doubleValue else { return nil }
        }
        if method == "ping" { return ["jsonrpc": "2.0", "id": id, "result": [String: Any]()] }
        return ["jsonrpc": "2.0", "id": id, "error": ["code": -32601, "message": "Method not supported by \(clientName)"]]
    }
}

/// JSON-RPC over stdio to a spawned MCP server.
public final class MCPStdioClient: @unchecked Sendable {
    /// Optional host hooks (for example, kernel process sampling in a desktop host) overriding `/bin/ps`.
    public nonisolated(unsafe) static var processRowsProvider: (@Sendable () -> [MCPProcessRow])?
    public nonisolated(unsafe) static var processIdentityChecker: (@Sendable ([(pid: Int32, command: String)]) -> [Int32: MCPProcessTable.IdentityState])?

    private let process = Process()
    private let stdinPipe = Pipe()
    private let stdoutPipe: Pipe
    private let stderrPipe: Pipe
    private let stdoutDrain: MCPPipeDrain
    private let stderrDrain: MCPPipeDrain
    private let stdoutReadLock = NSLock()
    private let stderrReadLock = NSLock()
    private let lock = NSLock()
    private let writeLock = NSLock()
    private var inputClosed = false
    private var starting = false
    private var launched = false
    private var stopped = false
    private var responseFailure: MCPError?
    private var terminationWhy: String?
    private var terminationError: MCPError?
    private var buffer = Data()
    private let maximumResponseBytes: Int
    private var pending: [Int: CheckedContinuation<JSONBox, Error>] = [:]
    private var stderrTail = Data()
    private var nextId = 1
    private var _launchedAt: Date?
    public var launchedAt: Date? { lock.withLock { _launchedAt } }

    internal var recordedTermination: (why: String, error: MCPError)? {
        lock.withLock {
            guard let why = terminationWhy, let err = terminationError else { return nil }
            return (why, err)
        }
    }

    public init(
        executable: String,
        args: [String],
        env: [String: String],
        cwd: String?,
        maximumResponseBytes: Int = MCPResponseLimits.maximumBytes
    ) {
        let output = Pipe()
        let error = Pipe()
        self.stdoutPipe = output
        self.stderrPipe = error
        self.stdoutDrain = MCPPipeDrain(output.fileHandleForReading)
        self.stderrDrain = MCPPipeDrain(error.fileHandleForReading)
        self.maximumResponseBytes = max(1, maximumResponseBytes)
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = args
        process.environment = env
        if let cwd { process.currentDirectoryURL = URL(fileURLWithPath: cwd) }
        process.standardInput = stdinPipe
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe
    }

    public func start() throws {
        try lock.withLock {
            if stopped { throw MCPError(description: "server stopped") }
            if launched || starting { throw MCPError(description: "server already started") }
            starting = true
        }
        let fd = stdinPipe.fileHandleForWriting.fileDescriptor
        let flags = fcntl(fd, F_GETFL)
        guard flags != -1, fcntl(fd, F_SETFL, flags | O_NONBLOCK) != -1,
              fcntl(fd, F_SETNOSIGPIPE, 1) != -1 else {
            lock.withLock { starting = false }
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        Self.ignoreSIGPIPE()
        process.terminationHandler = { [weak self] proc in
            guard let self else { return }
            let shouldStop = self.stdoutReadLock.withLock {
                let limit = max(64 << 10, min(self.maximumResponseBytes, MCPResponseLimits.maximumBytes))
                var drained = 0
                while drained < limit {
                    switch self.stdoutDrain.read() {
                    case .data(let data):
                        drained += data.count
                        if self.consume(data) { return true }
                    case .wouldBlock, .ended: return false
                    }
                }
                return false
            }
            self.drainStderr()
            if shouldStop { self.stop() }
            let tail = self.currentStderrText().trimmingCharacters(in: .whitespacesAndNewlines)
            let why = proc.terminationReason == .uncaughtSignal
                ? "killed by signal \(proc.terminationStatus)"
                : "exited with status \(proc.terminationStatus)"
            let exitErr = MCPError(description: "server \(why)" + (tail.isEmpty ? "" : ": \(tail.suffix(300))"))
            let all = self.lock.withLock { () -> [Int: CheckedContinuation<JSONBox, Error>] in
                self.launched = true
                self.starting = false
                if self.terminationError == nil {
                    self.terminationWhy = why
                    self.terminationError = exitErr
                }
                let p = self.pending
                self.pending = [:]
                return p
            }
            for (_, c) in all {
                c.resume(throwing: exitErr)
            }
        }
        do {
            try process.run()
        } catch {
            lock.withLock { starting = false }
            stdoutPipe.fileHandleForReading.readabilityHandler = nil
            stdoutDrain.close()
            stderrPipe.fileHandleForReading.readabilityHandler = nil
            stderrDrain.close()
            process.terminationHandler = nil
            throw error
        }
        let stoppedDuringStart = lock.withLock { () -> Bool in
            starting = false
            launched = true
            _launchedAt = Date()
            return stopped
        }
        if stoppedDuringStart {
            if process.isRunning {
                let pid = process.processIdentifier
                let rows = Self.processRowsProvider?() ?? MCPProcessTable.snapshot()
                let tree = Self.descendants(of: pid, in: rows)
                for d in tree { kill(d.pid, SIGTERM) }
                process.terminate()
                scheduleForceKill(tree: tree)
            }
            throw MCPError(description: "server stopped")
        }
        stdoutPipe.fileHandleForReading.readabilityHandler = { [weak self] h in
            guard let self else { h.readabilityHandler = nil; return }
            let shouldStop = self.stdoutReadLock.withLock {
                switch self.stdoutDrain.read() {
                case .data(let data): return self.consume(data)
                case .wouldBlock: return false
                case .ended: h.readabilityHandler = nil; return false
                }
            }
            if shouldStop { self.stop() }
        }
        stderrPipe.fileHandleForReading.readabilityHandler = { [weak self] h in
            guard let self else { h.readabilityHandler = nil; return }
            self.stderrReadLock.withLock {
                switch self.stderrDrain.read() {
                case .data(let data): self.appendStderr(data)
                case .wouldBlock: break
                case .ended: h.readabilityHandler = nil
                }
            }
        }
        if lock.withLock({ stopped }) {
            stdoutPipe.fileHandleForReading.readabilityHandler = nil
            stderrPipe.fileHandleForReading.readabilityHandler = nil
        }
    }

    deinit {
        stop()
    }

    private static let sigpipeOnce: Void = { signal(SIGPIPE, SIG_IGN) }()
    public static func ignoreSIGPIPE() { _ = sigpipeOnce }

    private func appendStderr(_ data: Data) {
        // Copy rather than slice so a flooding stderr cannot retain the growing backing buffer.
        lock.lock()
        stderrTail.append(data)
        if stderrTail.count > 8000 { stderrTail = Data(stderrTail.suffix(8000)) }
        lock.unlock()
    }

    private func drainStderr(limit: Int = 64 << 10) {
        stderrReadLock.withLock {
            var drained = 0
            while drained < limit {
                switch stderrDrain.read() {
                case .data(let data):
                    drained += data.count
                    appendStderr(data)
                case .wouldBlock, .ended:
                    return
                }
            }
        }
    }

    private func currentStderrText() -> String {
        lock.lock(); defer { lock.unlock() }
        return String(decoding: stderrTail, as: UTF8.self)
    }

    public var stderrText: String {
        drainStderr()
        return currentStderrText()
    }

    public var isRunning: Bool { process.isRunning }

    internal static func sanitizeTimeout(_ timeout: TimeInterval) -> TimeInterval {
        guard timeout.isFinite else { return 20 }
        guard timeout > 0 else { return 0.05 }
        return min(timeout, MCPProbe.handshakeCeiling)
    }

    internal static func formatTimeout(_ timeout: TimeInterval) -> String {
        if timeout >= 1, timeout.rounded() == timeout { return "\(Int(timeout))" }
        return String(format: "%.1f", max(0, timeout))
    }

    private func exitError() -> MCPError {
        if let recorded = lock.withLock({ responseFailure ?? terminationError }) { return recorded }
        guard lock.withLock({ launched }) else { return MCPError(description: "server not started") }
        guard !process.isRunning else { return MCPError(description: "server disconnected") }
        let tail = stderrText.trimmingCharacters(in: .whitespacesAndNewlines)
        let why = process.terminationReason == .uncaughtSignal
            ? "killed by signal \(process.terminationStatus)"
            : "exited with status \(process.terminationStatus)"
        let err = MCPError(description: "server \(why)" + (tail.isEmpty ? "" : ": \(tail.suffix(300))"))
        lock.withLock {
            if terminationError == nil {
                terminationWhy = why
                terminationError = err
            }
        }
        return err
    }

    private func consume(_ data: Data) -> Bool {
        var lines: [Data] = []
        let failure: MCPError? = lock.withLock {
            guard !stopped, responseFailure == nil else { return nil }
            var start = data.startIndex
            while start < data.endIndex {
                let end = data[start...].firstIndex(of: 0x0A) ?? data.endIndex
                guard end - start <= maximumResponseBytes - buffer.count else {
                    buffer = Data()
                    let error = MCPResponseLimits.exceeded(maximumResponseBytes)
                    responseFailure = error
                    return error
                }
                if end == data.endIndex {
                    buffer.append(data[start..<end])
                    break
                }
                if buffer.isEmpty { lines.append(Data(data[start..<end])) }
                else {
                    buffer.append(data[start..<end])
                    lines.append(buffer)
                    buffer = Data()
                }
                start = end + 1
            }
            return nil
        }
        for line in lines where !line.isEmpty {
            guard let obj = MCPJSONSupport.parseObject(line) else { continue }
            if let reply = JSONRPC.serverReply(obj) {
                do { try send(reply) }
                catch {
                    let failure = MCPError(description: "could not answer the server's request: \(error)")
                    let all = lock.withLock { responseFailure = failure; let p = pending; pending = [:]; return p }
                    for c in all.values { c.resume(throwing: failure) }
                    return true
                }
                continue
            }
            if let id = JSONRPC.responseID(obj) {
                guard let cont = takePending(id) else { continue }
                cont.resume(with: Result { try MCPHTTPClient.result(obj) })
            } else if JSONRPC.isNullIDError(obj) {
                let errResult = Result<JSONBox, any Error> { try MCPHTTPClient.result(obj) }
                let single: CheckedContinuation<JSONBox, Error>? = lock.withLock {
                    guard pending.count == 1, let onlyKey = pending.keys.first else { return nil }
                    return pending.removeValue(forKey: onlyKey)
                }
                single?.resume(with: errResult)
            }
        }
        if let failure {
            let all = lock.withLock { let p = pending; pending = [:]; return p }
            for c in all.values { c.resume(throwing: failure) }
            return true
        }
        return false
    }

    public func send(_ obj: [String: Any]) throws {
        try send(try Self.encode(obj))
    }

    private static func encode(_ obj: [String: Any]) throws -> Data {
        var data = try JSONSerialization.data(withJSONObject: obj)
        data.append(0x0A)
        return data
    }

    private func send(_ data: Data, timeout: TimeInterval = 5) throws {
        let effectiveTimeout = Self.sanitizeTimeout(timeout)
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(effectiveTimeout))
        func checkDeadline() throws {
            try Task.checkCancellation()
            if lock.withLock({ stopped }) { throw MCPError(description: "server stopped") }
            if clock.now >= deadline { throw MCPError(description: "timed out while sending a request to the server") }
        }
        while !writeLock.try() {
            try checkDeadline()
            Thread.sleep(forTimeInterval: 0.01)
        }
        defer { writeLock.unlock() }
        guard !inputClosed else { throw MCPError(description: "server stopped") }
        guard lock.withLock({ launched }) else { throw MCPError(description: "server not started") }
        guard process.isRunning else { throw exitError() }
        let fd = stdinPipe.fileHandleForWriting.fileDescriptor
        var offset = 0
        defer {
            if offset > 0 && offset < data.count {
                inputClosed = true
                try? stdinPipe.fileHandleForWriting.close()
            }
        }
        while offset < data.count {
            try checkDeadline()
            let written = data.withUnsafeBytes { bytes in
                Darwin.write(fd, bytes.baseAddress! + offset, min(64 << 10, data.count - offset))
            }
            if written > 0 { offset += written; continue }
            if written < 0, errno == EINTR { continue }
            if written < 0, errno == EAGAIN || errno == EWOULDBLOCK {
                Thread.sleep(forTimeInterval: 0.01)
                continue
            }
            let code = errno
            if code == EPIPE {
                if let err = lock.withLock({ responseFailure ?? terminationError }) { throw err }
                if !process.isRunning { throw exitError() }
            }
            throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
        }
    }

    public func notify(_ method: String, params: [String: Any] = [:]) {
        try? send(["jsonrpc": "2.0", "method": method, "params": params])
    }

    private func allocateId() -> Int { lock.withLock { let id = nextId; nextId += 1; return id } }

    private func registerPending(_ id: Int, _ c: CheckedContinuation<JSONBox, Error>) -> Bool {
        let failure: MCPError? = lock.withLock {
            if let responseFailure { return responseFailure }
            if stopped { return MCPError(description: "server stopped") }
            if let terminationError { return terminationError }
            pending[id] = c
            return nil
        }
        if let failure { c.resume(throwing: failure); return false }
        return true
    }

    private func takePending(_ id: Int) -> CheckedContinuation<JSONBox, Error>? {
        lock.withLock { pending.removeValue(forKey: id) }
    }

    public func request(_ method: String, params: [String: Any] = [:], timeout: TimeInterval) async throws -> [String: Any] {
        let effectiveTimeout = Self.sanitizeTimeout(timeout)
        let id = allocateId()
        let payload = try Self.encode(["jsonrpc": "2.0", "id": id, "method": method, "params": params])
        let box: JSONBox = try await withThrowingTaskGroup(of: JSONBox.self) { group in
            defer { group.cancelAll() }
            group.addTask {
                try await withCheckedThrowingContinuation { (c: CheckedContinuation<JSONBox, Error>) in
                    guard self.registerPending(id, c) else { return }
                    if Task.isCancelled { self.takePending(id)?.resume(throwing: CancellationError()); return }
                    do { try self.send(payload, timeout: effectiveTimeout) }
                    catch { self.takePending(id)?.resume(throwing: error) }
                }
            }
            group.addTask {
                do { try await Task.sleep(for: .seconds(effectiveTimeout)) }
                catch {
                    self.takePending(id)?.resume(throwing: CancellationError())
                    throw error
                }
                let err = MCPError(description: "timed out after \(Self.formatTimeout(effectiveTimeout)) s waiting for \(method)")
                self.takePending(id)?.resume(throwing: err)
                throw err
            }
            return try await group.next()!
        }
        return box.value
    }

    private func beginShutdown() -> (tree: [(pid: Int32, command: String)], shouldWait: Bool) {
        let alreadyStopped = lock.withLock { () -> Bool in
            let was = stopped
            stopped = true
            buffer = Data()
            return was
        }
        stdoutPipe.fileHandleForReading.readabilityHandler = nil
        stdoutDrain.close()
        stderrPipe.fileHandleForReading.readabilityHandler = nil
        stderrDrain.close()
        if !alreadyStopped {
            try? stdoutPipe.fileHandleForReading.close()
            try? stderrPipe.fileHandleForReading.close()
        }
        writeLock.withLock {
            if !inputClosed {
                inputClosed = true
                try? stdinPipe.fileHandleForWriting.close()
            }
        }
        var tree: [(pid: Int32, command: String)] = []
        var shouldWait = false
        if !alreadyStopped && process.isRunning {
            let pid = process.processIdentifier
            let rows = Self.processRowsProvider?() ?? MCPProcessTable.snapshot()
            tree = Self.descendants(of: pid, in: rows)
            for d in tree { kill(d.pid, SIGTERM) }
            process.terminate()
            shouldWait = true
        }
        let all = lock.withLock { let p = pending; pending = [:]; return p }
        for (_, c) in all { c.resume(throwing: MCPError(description: "server stopped")) }
        return (tree, shouldWait)
    }

    private func scheduleForceKill(tree: [(pid: Int32, command: String)], delay: TimeInterval = 1.5) {
        let identityChecker = Self.processIdentityChecker ?? MCPProcessTable.identityStates
        DispatchQueue.global().asyncAfter(deadline: .now() + delay) { [process] in
            if !tree.isEmpty {
                let states = identityChecker(tree)
                for d in tree where states[d.pid] == .same { kill(d.pid, SIGKILL) }
            }
            if process.isRunning { kill(process.processIdentifier, SIGKILL) }
        }
    }

    public func stop() {
        let (tree, shouldWait) = beginShutdown()
        if shouldWait {
            scheduleForceKill(tree: tree)
        }
    }

    /// Stops the child process and its descendant tree, awaiting clean exit up to `gracePeriod` before escalating to `SIGKILL`.
    public func stopAndWait(gracePeriod: TimeInterval = 1.5) async {
        let (tree, shouldWait) = beginShutdown()
        guard shouldWait else { return }
        let effectiveGrace = gracePeriod.isFinite && gracePeriod > 0 ? min(gracePeriod, 5.0) : 0.2
        let identityChecker = Self.processIdentityChecker ?? MCPProcessTable.identityStates
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(effectiveGrace))
        while clock.now < deadline {
            let descendantsAlive: Bool
            if tree.isEmpty {
                descendantsAlive = false
            } else if process.isRunning {
                descendantsAlive = true
            } else {
                let states = identityChecker(tree)
                descendantsAlive = tree.contains { states[$0.pid] == .same }
            }
            if !process.isRunning && !descendantsAlive { return }
            do {
                try await Task.sleep(for: .milliseconds(25))
            } catch {
                scheduleForceKill(tree: tree, delay: 0.25)
                return
            }
        }
        if !tree.isEmpty {
            let states = identityChecker(tree)
            for d in tree where states[d.pid] == .same { kill(d.pid, SIGKILL) }
        }
        if process.isRunning {
            kill(process.processIdentifier, SIGKILL)
            let reapDeadline = clock.now.advanced(by: .milliseconds(250))
            while process.isRunning && clock.now < reapDeadline {
                try? await Task.sleep(for: .milliseconds(10))
            }
        }
    }

    /// Every process under `root` in one process-table snapshot, deepest first.
    /// Never returns pid 1 or below, and never `root` itself.
    public nonisolated static func descendants(of root: Int32, in rows: [MCPProcessRow]) -> [(pid: Int32, command: String)] {
        var byParent: [Int32: [MCPProcessRow]] = [:]
        for row in rows where row.pid > 1 && row.pid != row.ppid { byParent[row.ppid, default: []].append(row) }
        var levels: [[(pid: Int32, command: String)]] = []
        var seen: Set<Int32> = [root]
        var frontier = [root]
        while !frontier.isEmpty {
            var level: [(pid: Int32, command: String)] = []
            var next: [Int32] = []
            for parent in frontier {
                for child in byParent[parent] ?? [] where seen.insert(child.pid).inserted {
                    level.append((child.pid, child.args))
                    next.append(child.pid)
                }
            }
            if !level.isEmpty { levels.append(level) }
            frontier = next
        }
        return levels.reversed().flatMap { $0 }
    }
}

/// One dispatched Server-Sent Event.
public struct ServerSentEvent: Equatable, Sendable {
    public var event: String
    public var data: String

    public init(event: String, data: String) {
        self.event = event
        self.data = data
    }
}

/// Byte-at-a-time `text/event-stream` framing shared by Streamable HTTP and legacy SSE transports.
public struct ServerSentEventDecoder: Sendable {
    private var line = Data()
    private var dataFields: [String] = []
    private var eventType = ""
    private var afterCR = false
    private var firstLine = true
    private let maximumBytes: Int
    private var eventBytes = 0
    public private(set) var exceededLimit = false

    public init(maximumBytes: Int = MCPResponseLimits.maximumBytes) {
        self.maximumBytes = max(1, maximumBytes)
    }

    public mutating func consume(_ byte: UInt8) -> ServerSentEvent? {
        guard !exceededLimit else { return nil }
        if afterCR {
            afterCR = false
            if byte == 0x0A { return nil }
        }
        guard byte == 0x0A || byte == 0x0D else {
            guard eventBytes < maximumBytes else {
                exceededLimit = true
                line = Data(); dataFields = []; eventType = ""
                return nil
            }
            eventBytes += 1
            line.append(byte)
            return nil
        }
        afterCR = byte == 0x0D
        let lineBytes = line.count
        var text = String(decoding: line, as: UTF8.self)
        line.removeAll(keepingCapacity: true)
        if firstLine {
            firstLine = false
            if text.hasPrefix("\u{FEFF}") { text.removeFirst() }
        }
        if text.isEmpty {
            defer { dataFields.removeAll(keepingCapacity: true); eventType = ""; eventBytes = 0 }
            guard !dataFields.isEmpty else { return nil }
            return ServerSentEvent(event: eventType.isEmpty ? "message" : eventType, data: dataFields.joined(separator: "\n"))
        }
        if text.hasPrefix(":") {
            eventBytes = max(0, eventBytes - lineBytes)
            return nil
        }
        var field = Substring(text), value = Substring("")
        if let colon = text.firstIndex(of: ":") {
            field = text[..<colon]
            value = text[text.index(after: colon)...]
            if value.first == " " { value = value.dropFirst() }
        }
        switch field {
        case "data": dataFields.append(String(value))
        case "event": eventType = String(value)
        default: break
        }
        return nil
    }

    public static func events(in text: String) -> [ServerSentEvent] {
        var decoder = ServerSentEventDecoder()
        return text.utf8.compactMap { decoder.consume($0) }
    }
}

/// Common interface implemented by Streamable HTTP and legacy HTTP+SSE transports.
public protocol MCPRemoteClient: AnyObject, Sendable {
    func request(_ method: String, params: [String: Any], timeout: TimeInterval, isNotification: Bool) async throws -> [String: Any]
}

/// Ensures configured credentials and MCP session headers never redirect across origins.
public final class MCPRedirectPolicy: NSObject, URLSessionTaskDelegate, Sendable {
    private let requiredOrigin: String?

    public init(requiredOrigin: String? = nil) { self.requiredOrigin = requiredOrigin }

    public func request(to url: URL, timeout: TimeInterval) -> URLRequest {
        var request = URLRequest(url: url, timeoutInterval: timeout)
        request.httpShouldHandleCookies = false
        return request
    }

    public static func origin(_ url: URL) -> String {
        let scheme = (url.scheme ?? "").lowercased()
        let rawHost = (url.host ?? "").lowercased()
        let host = rawHost.contains(":") && !rawHost.hasPrefix("[") ? "[\(rawHost)]" : rawHost
        return "\(scheme)://\(host):\(url.port ?? (scheme == "https" ? 443 : 80))"
    }

    public static func allows(from source: URL, to destination: URL) -> Bool {
        guard let scheme = destination.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let host = destination.host, !host.isEmpty, destination.user == nil, destination.password == nil else { return false }
        if origin(source) == origin(destination) { return true }
        return source.scheme?.lowercased() == "http" && scheme == "https"
            && source.host?.lowercased() == host.lowercased()
            && (source.port ?? 80) == 80 && (destination.port ?? 443) == 443
    }

    public func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                           newRequest request: URLRequest) async -> URLRequest? {
        guard let source = response.url, let destination = request.url,
              Self.allows(from: source, to: destination),
              requiredOrigin.map({ $0 == Self.origin(destination) }) ?? true else { return nil }
        return request
    }

    public static func refusal(_ status: Int) -> MCPError? {
        guard (300..<400).contains(status) else { return nil }
        return MCPError(description: "HTTP \(status): redirect refused; MCP credentials stay on the configured server. Check the server URL in its configuration.", httpStatusCode: status)
    }
}

/// Streamable-HTTP MCP client (supporting JSON and `text/event-stream` responses).
public final class MCPHTTPClient: MCPRemoteClient, @unchecked Sendable {
    public let url: URL
    private let lock = NSLock()
    private var _headers: [String: String]
    public var headers: [String: String] {
        get { lock.withLock { _headers } }
        set { lock.withLock { _headers = newValue } }
    }
    private var sessionId: String?
    private var protocolVersion: String?
    private var nextId = 1
    private let maximumResponseBytes: Int
    private let redirects: MCPRedirectPolicy

    public init(
        url: URL,
        headers: [String: String],
        maximumResponseBytes: Int = MCPResponseLimits.maximumBytes,
        redirects: MCPRedirectPolicy = MCPRedirectPolicy()
    ) {
        self.redirects = redirects
        self.url = url
        self._headers = headers
        self.maximumResponseBytes = max(1, maximumResponseBytes)
    }

    public static func messages(inEventStream text: String) -> [[String: Any]] {
        var decoder = EventStreamDecoder()
        var out: [[String: Any]] = []
        for byte in text.utf8 {
            if let message = decoder.consume(byte) { out.append(message) }
        }
        return out
    }

    private struct EventStreamDecoder {
        private var events: ServerSentEventDecoder
        var exceededLimit: Bool { events.exceededLimit }
        init(maximumBytes: Int = MCPResponseLimits.maximumBytes) { events = ServerSentEventDecoder(maximumBytes: maximumBytes) }

        mutating func consume(_ byte: UInt8) -> [String: Any]? {
            events.consume(byte).flatMap { MCPJSONSupport.parseObject(Data($0.data.utf8)) }
        }
    }

    public func request(_ method: String, params: [String: Any] = [:], timeout: TimeInterval, isNotification: Bool = false) async throws -> [String: Any] {
        let effectiveTimeout = MCPStdioClient.sanitizeTimeout(timeout)
        let (id, snapshotHeaders, currentSession, currentProtocol) = lock.withLock { () -> (Int, [String: String], String?, String?) in
            let assigned = nextId
            if !isNotification { nextId += 1 }
            return (assigned, _headers, sessionId, protocolVersion)
        }
        var req = redirects.request(to: url, timeout: effectiveTimeout)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("application/json, text/event-stream", forHTTPHeaderField: "Accept")
        if let currentProtocol { req.setValue(currentProtocol, forHTTPHeaderField: "MCP-Protocol-Version") }
        for (k, v) in snapshotHeaders { req.setValue(v, forHTTPHeaderField: k) }
        if let currentSession { req.setValue(currentSession, forHTTPHeaderField: "Mcp-Session-Id") }
        var body: [String: Any] = ["jsonrpc": "2.0", "method": method, "params": params]
        if !isNotification { body["id"] = id }
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        let request = req
        let (reply, response) = try await withThrowingTaskGroup(of: (JSONBox, HTTPURLResponse).self) { group in
            defer { group.cancelAll() }
            group.addTask { try await Self.readResponse(request, id: id, isNotification: isNotification, maximumBytes: self.maximumResponseBytes, redirects: self.redirects) }
            group.addTask {
                try await Task.sleep(for: .seconds(effectiveTimeout))
                throw MCPError(description: "timed out after \(MCPStdioClient.formatTimeout(effectiveTimeout)) s waiting for \(method)")
            }
            return try await group.next()!
        }
        lock.withLock {
            if let sid = response.value(forHTTPHeaderField: "Mcp-Session-Id"), !sid.isEmpty { sessionId = sid }
            if method == "initialize", !isNotification, let version = reply.value["protocolVersion"] as? String, !version.isEmpty {
                protocolVersion = version
            }
        }
        return reply.value
    }

    private static func readResponse(_ request: URLRequest, id: Int, isNotification: Bool, maximumBytes: Int, redirects: MCPRedirectPolicy) async throws -> (JSONBox, HTTPURLResponse) {
        let (bytes, response) = try await URLSession.shared.bytes(for: request, delegate: redirects)
        defer { bytes.task.cancel() }
        guard let http = response as? HTTPURLResponse else { throw MCPError(description: "no HTTP response") }
        if let refusal = MCPRedirectPolicy.refusal(http.statusCode) { throw refusal }
        if http.statusCode == 401 || http.statusCode == 403 {
            throw MCPError(description: "HTTP request rejected (HTTP \(http.statusCode)); use the selected tool's login or access management flow", httpStatusCode: http.statusCode)
        }
        guard (200..<300).contains(http.statusCode) else {
            var detail = Data()
            for try await byte in bytes {
                detail.append(byte)
                if detail.count == 200 { break }
            }
            throw MCPError(description: "HTTP \(http.statusCode): \(String(decoding: detail, as: UTF8.self))", httpStatusCode: http.statusCode)
        }
        if isNotification { return (JSONBox(value: [:]), http) }
        let ct = (http.value(forHTTPHeaderField: "Content-Type") ?? "").lowercased()
        if ct.contains("text/event-stream") {
            var decoder = EventStreamDecoder(maximumBytes: maximumBytes)
            for try await byte in bytes {
                if let message = decoder.consume(byte) {
                    if let reply = JSONRPC.serverReply(message) {
                        try await answerServer(reply, using: request, sessionID: http.value(forHTTPHeaderField: "Mcp-Session-Id"), redirects: redirects)
                    } else if matches(message, id: id) {
                        return (try result(message), http)
                    } else if JSONRPC.isNullIDError(message) {
                        return (try result(message), http)
                    }
                }
                if decoder.exceededLimit { throw MCPResponseLimits.exceeded(maximumBytes) }
            }
        } else {
            var data = Data()
            for try await byte in bytes {
                guard data.count < maximumBytes else { throw MCPResponseLimits.exceeded(maximumBytes) }
                data.append(byte)
            }
            if let message = MCPJSONSupport.parseObject(data) {
                if matches(message, id: id) {
                    return (try result(message), http)
                }
                if JSONRPC.isNullIDError(message) {
                    return (try result(message), http)
                }
            }
        }
        throw MCPError(description: "no response for request \(id)")
    }

    private static func answerServer(_ reply: [String: Any], using original: URLRequest, sessionID: String?, redirects: MCPRedirectPolicy) async throws {
        var request = original
        request.httpBody = try JSONSerialization.data(withJSONObject: reply)
        if let sessionID, !sessionID.isEmpty { request.setValue(sessionID, forHTTPHeaderField: "Mcp-Session-Id") }
        let (bytes, response) = try await URLSession.shared.bytes(for: request, delegate: redirects)
        defer { bytes.task.cancel() }
        guard let http = response as? HTTPURLResponse else { throw MCPError(description: "no HTTP response to the server-request reply") }
        if let refusal = MCPRedirectPolicy.refusal(http.statusCode) { throw refusal }
        guard (200..<300).contains(http.statusCode) else {
            throw MCPError(description: "HTTP \(http.statusCode) while answering the server's request", httpStatusCode: http.statusCode)
        }
    }

    private static func matches(_ message: [String: Any], id: Int) -> Bool {
        JSONRPC.responseID(message) == id
    }

    public static func result(_ message: [String: Any]) throws -> JSONBox {
        if let err = message["error"] as? [String: Any] {
            throw MCPError(description: "\(err["message"] ?? "error") (code \(err["code"] ?? "?"))")
        }
        guard let result = message["result"] as? [String: Any] else {
            throw MCPError(description: "invalid JSON-RPC response")
        }
        return JSONBox(value: result)
    }
}

/// Legacy HTTP+SSE MCP client (protocol revision 2024-11-05).
public final class MCPSSEClient: MCPRemoteClient, @unchecked Sendable {
    public let url: URL
    private let lock = NSLock()
    private var _headers: [String: String]
    public var headers: [String: String] {
        get { lock.withLock { _headers } }
        set { lock.withLock { _headers = newValue } }
    }
    private static let maxQueuedServerReplies = 64
    private var nextId = 1
    private var listener: Task<Void, Never>?
    private var pendingServerReplies: [(payload: Data, timeout: TimeInterval)] = []
    private var replyWorker: Task<Void, Never>?
    private var connection: URLSessionTask?
    private var closed = false
    private var failure: (any Error)?
    private let endpoint = Reply<URL>()
    private var pending: [Int: Reply<JSONBox>] = [:]
    private let maximumResponseBytes: Int
    private let redirects: MCPRedirectPolicy

    public init(
        url: URL,
        headers: [String: String],
        maximumResponseBytes: Int = MCPResponseLimits.maximumBytes,
        redirects: MCPRedirectPolicy = MCPRedirectPolicy()
    ) {
        self.redirects = redirects
        self.url = url
        self._headers = headers
        self.maximumResponseBytes = max(1, maximumResponseBytes)
    }

    public func request(_ method: String, params: [String: Any] = [:], timeout: TimeInterval, isNotification: Bool = false) async throws -> [String: Any] {
        let effectiveTimeout = MCPStdioClient.sanitizeTimeout(timeout)
        var body: [String: Any] = ["jsonrpc": "2.0", "method": method, "params": params]
        let id: Int? = isNotification ? nil : lock.withLock { let id = nextId; nextId += 1; return id }
        if let id { body["id"] = id }
        let payload = try JSONSerialization.data(withJSONObject: body)
        let reply = try id.map { try open($0) }
        defer { if let id { discard(id) } }
        let box = try await withThrowingTaskGroup(of: JSONBox.self) { group in
            defer { group.cancelAll() }
            group.addTask {
                let endpoint = try await self.connect(timeout: effectiveTimeout)
                try await self.post(payload, to: endpoint, id: id, timeout: effectiveTimeout)
                guard let reply else { return JSONBox(value: [:]) }
                return try await reply.value()
            }
            group.addTask {
                try await Task.sleep(for: .seconds(effectiveTimeout))
                let why = self.endpoint.isResolved ? "" : " (the server's event stream never named an endpoint to post to)"
                throw MCPError(description: "timed out after \(MCPStdioClient.formatTimeout(effectiveTimeout)) s waiting for \(method)\(why)")
            }
            return try await group.next()!
        }
        return box.value
    }

    public func close() {
        let (listener, replyWorker, connection) = lock.withLock {
            closed = true
            pendingServerReplies.removeAll()
            let worker = self.replyWorker
            self.replyWorker = nil
            return (self.listener, worker, self.connection)
        }
        fail(MCPError(description: "connection closed"))
        listener?.cancel()
        replyWorker?.cancel()
        connection?.cancel()
    }

    public static func endpointURL(_ data: String, stream: URL) throws -> URL {
        let text = data.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, let resolved = URL(string: text, relativeTo: stream)?.absoluteURL,
              resolved.user == nil, resolved.password == nil,
              ["http", "https"].contains(resolved.scheme?.lowercased() ?? "") else {
            throw MCPError(description: "the server named an unusable endpoint: \(text.prefix(200))")
        }
        guard MCPRedirectPolicy.origin(resolved) == MCPRedirectPolicy.origin(stream) else {
            throw MCPError(description: "the server named an endpoint on another origin (\(MCPRedirectPolicy.origin(resolved))) than its event stream (\(MCPRedirectPolicy.origin(stream))); the configured headers are not sent there")
        }
        return resolved
    }

    public static func reply(in event: ServerSentEvent) -> (id: Int, result: Result<JSONBox, any Error>)? {
        guard event.event == "message", let message = MCPJSONSupport.parseObject(Data(event.data.utf8)),
              let id = JSONRPC.responseID(message) else { return nil }
        return (id, Result { try MCPHTTPClient.result(message) })
    }

    private func open(_ id: Int) throws -> Reply<JSONBox> {
        try lock.withLock {
            if let failure { throw failure }
            let reply = Reply<JSONBox>()
            pending[id] = reply
            return reply
        }
    }

    private func discard(_ id: Int) { _ = lock.withLock { pending.removeValue(forKey: id) } }

    private func connect(timeout: TimeInterval) async throws -> URL {
        lock.withLock {
            guard listener == nil, !closed else { return }
            listener = Task { await self.listen(timeout: timeout) }
        }
        return try await endpoint.value()
    }

    private func listen(timeout: TimeInterval) async {
        do {
            var req = redirects.request(to: url, timeout: MCPProbe.handshakeCeiling)
            req.httpMethod = "GET"
            req.setValue("text/event-stream", forHTTPHeaderField: "Accept")
            req.setValue("no-cache", forHTTPHeaderField: "Cache-Control")
            for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
            let (bytes, response) = try await URLSession.shared.bytes(for: req, delegate: redirects)
            defer { bytes.task.cancel() }
            lock.withLock { connection = bytes.task }
            try Task.checkCancellation()
            guard let http = response as? HTTPURLResponse else { throw MCPError(description: "no HTTP response") }
            if !(200..<300).contains(http.statusCode) {
                var detail = Data()
                for try await byte in bytes {
                    detail.append(byte)
                    if detail.count == 200 { break }
                }
                let hint = [404, 405].contains(http.statusCode) ? " (if this server speaks Streamable HTTP, configure it as type \"http\")" : ""
                throw Self.statusError(http.statusCode, detail: detail, hint: hint) ?? MCPError(description: "HTTP \(http.statusCode)")
            }
            let ct = (http.value(forHTTPHeaderField: "Content-Type") ?? "").lowercased()
            guard ct.isEmpty || ct.contains("text/event-stream") else {
                throw MCPError(description: "expected an event stream, got \(ct) (if this server speaks Streamable HTTP, configure it as type \"http\")")
            }
            let base = http.url ?? url
            var decoder = ServerSentEventDecoder(maximumBytes: maximumResponseBytes)
            for try await byte in bytes {
                if let event = decoder.consume(byte) { try await dispatch(event, base: base, timeout: timeout) }
                if decoder.exceededLimit { throw MCPResponseLimits.exceeded(maximumResponseBytes) }
            }
            throw MCPError(description: "the server closed its event stream")
        } catch {
            fail(error)
        }
    }

    private func dispatch(_ event: ServerSentEvent, base: URL, timeout: TimeInterval) async throws {
        if event.event == "endpoint" {
            endpoint.resolve(Result { try Self.endpointURL(event.data, stream: base) })
        } else if event.event == "message", let message = MCPJSONSupport.parseObject(Data(event.data.utf8)),
                  let reply = JSONRPC.serverReply(message) {
            let payload = try JSONSerialization.data(withJSONObject: reply)
            enqueueServerReply(payload: payload, timeout: timeout)
        } else if let (id, result) = Self.reply(in: event) {
            lock.withLock { pending[id] }?.resolve(result)
        } else if event.event == "message",
                  let message = MCPJSONSupport.parseObject(Data(event.data.utf8)),
                  JSONRPC.isNullIDError(message) {
            let errResult = Result<JSONBox, any Error> { try MCPHTTPClient.result(message) }
            let single: Reply<JSONBox>? = lock.withLock {
                guard pending.count == 1 else { return nil }
                return pending.values.first
            }
            single?.resolve(errResult)
        }
    }

    private func enqueueServerReply(payload: Data, timeout: TimeInterval) {
        lock.withLock {
            guard !closed, pendingServerReplies.count < Self.maxQueuedServerReplies else { return }
            pendingServerReplies.append((payload, timeout))
            if replyWorker == nil {
                replyWorker = Task { [weak self] in
                    await self?.drainServerReplies()
                }
            }
        }
    }

    private func drainServerReplies() async {
        while !Task.isCancelled {
            let next: (payload: Data, timeout: TimeInterval)? = lock.withLock {
                guard !closed, !pendingServerReplies.isEmpty else {
                    replyWorker = nil
                    return nil
                }
                return pendingServerReplies.removeFirst()
            }
            guard let item = next else { return }
            do {
                let destination = try await endpoint.value()
                try await post(item.payload, to: destination, id: nil, timeout: item.timeout)
            } catch {}
        }
        lock.withLock { replyWorker = nil }
    }

    private func post(_ payload: Data, to endpoint: URL, id: Int?, timeout: TimeInterval) async throws {
        var req = redirects.request(to: endpoint, timeout: timeout)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
        req.httpBody = payload
        let (bytes, response) = try await URLSession.shared.bytes(for: req, delegate: redirects)
        defer { bytes.task.cancel() }
        guard let http = response as? HTTPURLResponse else { throw MCPError(description: "no HTTP response") }
        var data = Data()
        let limit = (200..<300).contains(http.statusCode) ? maximumResponseBytes : 200
        for try await byte in bytes {
            if data.count == limit {
                if (200..<300).contains(http.statusCode) { throw MCPResponseLimits.exceeded(maximumResponseBytes) }
                break
            }
            data.append(byte)
        }
        if let error = Self.statusError(http.statusCode, detail: data) { throw error }
        if let id, let message = MCPJSONSupport.parseObject(data) {
            if JSONRPC.responseID(message) == id || JSONRPC.isNullIDError(message) {
                lock.withLock { pending[id] }?.resolve(Result { try MCPHTTPClient.result(message) })
            }
        }
    }

    private static func statusError(_ status: Int, detail: Data, hint: String = "") -> MCPError? {
        if let refusal = MCPRedirectPolicy.refusal(status) { return refusal }
        if status == 401 || status == 403 {
            return MCPError(description: "HTTP request rejected (HTTP \(status)); use the selected tool's login or access management flow", httpStatusCode: status)
        }
        guard !(200..<300).contains(status) else { return nil }
        return MCPError(description: "HTTP \(status): \(String(decoding: detail.prefix(200), as: UTF8.self))\(hint)", httpStatusCode: status)
    }

    private func fail(_ error: any Error) {
        let waiting = lock.withLock { () -> [Reply<JSONBox>] in
            if failure == nil { failure = error }
            return Array(pending.values)
        }
        endpoint.resolve(.failure(error))
        for reply in waiting { reply.resolve(.failure(error)) }
    }

    private final class Reply<Value: Sendable>: @unchecked Sendable {
        private let lock = NSLock()
        private var result: Result<Value, any Error>?
        private var waiters: [UUID: CheckedContinuation<Value, any Error>] = [:]
        private var cancelled: Set<UUID> = []

        var isResolved: Bool { lock.withLock { result != nil } }

        func resolve(_ r: Result<Value, any Error>) {
            let waiting = lock.withLock { () -> [CheckedContinuation<Value, any Error>] in
                guard result == nil else { return [] }
                result = r
                cancelled.removeAll()
                defer { waiters = [:] }
                return Array(waiters.values)
            }
            for w in waiting { w.resume(with: r) }
        }

        func value() async throws -> Value {
            let token = UUID()
            return try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { (c: CheckedContinuation<Value, any Error>) in
                    let now = lock.withLock { () -> Result<Value, any Error>? in
                        if let result { return result }
                        if cancelled.remove(token) != nil { return .failure(CancellationError()) }
                        waiters[token] = c
                        return nil
                    }
                    if let now { c.resume(with: now) }
                }
            } onCancel: {
                let waiter = lock.withLock { () -> CheckedContinuation<Value, any Error>? in
                    if let c = waiters.removeValue(forKey: token) { return c }
                    if result == nil { cancelled.insert(token) }
                    return nil
                }
                waiter?.resume(throwing: CancellationError())
            }
        }
    }
}
