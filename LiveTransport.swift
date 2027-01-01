import Foundation
import Darwin
import Dispatch

enum LiveTransportError: LocalizedError {
    case system(String, Int32), invalidPeer, unsafePath, timeout, tooLarge, disconnected, alreadyRunning

    var errorDescription: String? {
        switch self {
        case let .system(op, code): return "\(op) · \(String(cString: strerror(code)))"
        case .invalidPeer: return "无法确认 MSM 进程身份"
        case .unsafePath: return "MSM 本地连接路径不安全"
        case .timeout: return "MSM 请求超时"
        case .tooLarge: return "MSM 请求或响应过大"
        case .disconnected: return "MSM 连接已断开"
        case .alreadyRunning: return "当前进程已开启 MSM 连接"
        }
    }
}

final class LiveTransport {
    private typealias Failure = LiveTransportError
    private static let requestLimit = 16 << 20
    private static let responseLimit = 128 << 20
    private static let timeout: DispatchTimeInterval = .seconds(15)
    private static let lifecycle = NSLock()
    private static var bound = Set<String>()

    private final class Directory {
        let path: String
        let fd: Int32

        init() throws {
            var tmp = [CChar](repeating: 0, count: Int(PATH_MAX))
            let length = confstr(_CS_DARWIN_USER_TEMP_DIR, &tmp, tmp.count)
            guard length > 1, length <= tmp.count else { throw Failure.unsafePath }
            var base = String(cString: tmp)
            if base.hasPrefix("/var/") { base = "/private" + base }
            if !base.hasSuffix("/") { base += "/" }
            let name = ProcessInfo.processInfo.environment["MSM_QA"] == "1" ? "MSM.personal.qa" : "MSM.personal"
            path = base + name
            let parent = open(base, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW_ANY)
            guard parent >= 0 else { throw Failure.system("open", errno) }
            defer { Darwin.close(parent) }
            try Self.verify(parent)
            guard mkdirat(parent, name, 0o700) == 0 || errno == EEXIST else { throw Failure.system("mkdir", errno) }
            let dir = openat(parent, name, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW)
            guard dir >= 0 else { throw Failure.unsafePath }
            do { try Self.verify(dir) } catch { Darwin.close(dir); throw error }
            fd = dir
        }

        deinit { Darwin.close(fd) }

        private static func verify(_ fd: Int32) throws {
            var st = stat()
            guard fstat(fd, &st) == 0, st.st_uid == geteuid(), st.st_mode & 0o777 == 0o700 else {
                throw Failure.unsafePath
            }
        }

        func existing(_ name: String) throws -> ino_t? {
            var st = stat()
            if fstatat(fd, name, &st, AT_SYMLINK_NOFOLLOW) < 0 {
                if errno == ENOENT { return nil }
                throw Failure.system("stat", errno)
            }
            guard st.st_uid == geteuid(), st.st_mode & S_IFMT == S_IFSOCK, st.st_mode & 0o777 == 0o600 else {
                throw Failure.unsafePath
            }
            return st.st_ino
        }
    }

    private final class Channel {
        let fd: Int32

        init(_ accepted: Int32? = nil) throws {
            let s = accepted ?? socket(AF_UNIX, SOCK_STREAM, 0)
            guard s >= 0 else { throw Failure.system("socket", errno) }
            var yes: Int32 = 1
            guard fcntl(s, F_SETFD, FD_CLOEXEC) >= 0, fcntl(s, F_SETFL, O_NONBLOCK) >= 0,
                  setsockopt(s, SOL_SOCKET, SO_NOSIGPIPE, &yes, socklen_t(MemoryLayout.size(ofValue: yes))) == 0 else {
                let error = Failure.system("socket options", errno)
                Darwin.close(s)
                throw error
            }
            fd = s
        }

        deinit { Darwin.close(fd) }

        func verify(pid: Int32? = nil) throws {
            var uid: uid_t = 0, gid: gid_t = 0
            guard getpeereid(fd, &uid, &gid) == 0, uid == geteuid() else { throw Failure.invalidPeer }
            if let expected = pid {
                var actual: Int32 = 0, length = socklen_t(MemoryLayout<Int32>.size)
                guard getsockopt(fd, SOL_LOCAL, LOCAL_PEERPID, &actual, &length) == 0,
                      actual == expected else { throw Failure.invalidPeer }
            }
        }

        func address(_ path: String, bindServer: Bool, until deadline: DispatchTime) throws {
            var addr = sockaddr_un()
            let bytes = path.utf8CString
            guard bytes.count <= MemoryLayout.size(ofValue: addr.sun_path) else { throw Failure.unsafePath }
            addr.sun_family = sa_family_t(AF_UNIX)
            addr.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
            withUnsafeMutableBytes(of: &addr.sun_path) { dest in bytes.withUnsafeBytes { dest.copyBytes(from: $0) } }
            let length = socklen_t(addr.sun_len)
            let rc = withUnsafePointer(to: &addr) { pointer in
                pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    bindServer ? Darwin.bind(fd, $0, length) : Darwin.connect(fd, $0, length)
                }
            }
            if rc == 0 { return }
            if bindServer || errno != EINPROGRESS { throw Failure.system(bindServer ? "bind" : "connect", errno) }
            try wait(POLLOUT, until: deadline)
            var error: Int32 = 0, size = socklen_t(MemoryLayout<Int32>.size)
            guard getsockopt(fd, SOL_SOCKET, SO_ERROR, &error, &size) == 0 else { throw Failure.system("connect", errno) }
            guard error == 0 else { throw Failure.system("connect", error) }
        }

        private func wait(_ event: Int32, until deadline: DispatchTime) throws {
            var item = pollfd(fd: fd, events: Int16(event), revents: 0)
            while true {
                let now = DispatchTime.now()
                guard now < deadline else { throw Failure.timeout }
                let ms = (deadline.uptimeNanoseconds - now.uptimeNanoseconds + 999_999) / 1_000_000
                let n = poll(&item, 1, Int32(ms))
                if n > 0 { return }
                if n == 0 { throw Failure.timeout }
                if errno != EINTR { throw Failure.system("poll", errno) }
            }
        }

        func read(_ length: Int, until deadline: DispatchTime) throws -> Data {
            var data = Data(count: length)
            try data.withUnsafeMutableBytes { (raw: UnsafeMutableRawBufferPointer) in
                var offset = 0
                while offset < length {
                    guard DispatchTime.now() < deadline else { throw Failure.timeout }
                    let n = recv(fd, raw.baseAddress!.advanced(by: offset), length-offset, 0)
                    if n > 0 { offset += n }
                    else if n == 0 { throw DispatchTime.now() >= deadline ? Failure.timeout : Failure.disconnected }
                    else if errno == EAGAIN { try wait(POLLIN, until: deadline) }
                    else if errno != EINTR { throw Failure.system("recv", errno) }
                }
            }
            return data
        }

        func write(_ data: Data, until deadline: DispatchTime) throws {
            try data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
                var offset = 0
                while offset < raw.count {
                    guard DispatchTime.now() < deadline else { throw Failure.timeout }
                    let n = send(fd, raw.baseAddress!.advanced(by: offset), raw.count-offset, 0)
                    if n > 0 { offset += n }
                    else if n == 0 { throw Failure.disconnected }
                    else if errno == EAGAIN { try wait(POLLOUT, until: deadline) }
                    else if errno != EINTR { throw Failure.system("send", errno) }
                }
            }
        }

        // One request and one response per connection. Both carry a big-endian
        // length. Only the request has a preceding monotonic deadline.
        func readFrame(limit: Int, until deadline: DispatchTime) throws -> Data {
            let length = try read(4, until: deadline).withUnsafeBytes { $0.loadUnaligned(as: UInt32.self).bigEndian }
            guard length <= limit else { throw Failure.tooLarge }
            return try read(Int(length), until: deadline)
        }

        func writeFrame(_ data: Data, limit: Int, until deadline: DispatchTime) throws {
            guard data.count <= limit else { throw Failure.tooLarge }
            try write(withUnsafeBytes(of: UInt32(data.count).bigEndian) { Data($0) }, until: deadline)
            try write(data, until: deadline)
        }

        var waitingForReply: Bool {
            var byte: UInt8 = 0
            return recv(fd, &byte, 1, MSG_PEEK | MSG_DONTWAIT) < 0 && errno == EAGAIN
        }
    }

    private static func connect(_ dir: Directory, pid: Int32, until deadline: DispatchTime) throws -> Channel {
        guard pid > 0, try dir.existing("\(pid).sock") != nil else { throw Failure.invalidPeer }
        let client = try Channel()
        try client.address(dir.path + "/\(pid).sock", bindServer: false, until: deadline)
        try client.verify(pid: pid)
        return client
    }

    static func sessions() throws -> [Int32] {
        let dir = try Directory()
        let names = try FileManager.default.contentsOfDirectory(atPath: dir.path)
        return names.compactMap { name -> Int32? in
            guard let pid = Int32(name.dropLast(5)), name == "\(pid).sock", pid > 0,
                  kill(pid, 0) == 0,
                  (try? connect(dir, pid: pid, until: .now() + .milliseconds(250))) != nil else { return nil }
            return pid
        }.sorted()
    }

    static func call(pid: Int32, data: Data) throws -> Data {
        guard data.count <= requestLimit else { throw Failure.tooLarge }
        let deadline = DispatchTime.now() + timeout
        let channel = try connect(Directory(), pid: pid, until: deadline)
        try channel.write(withUnsafeBytes(of: deadline.uptimeNanoseconds.bigEndian) { Data($0) }, until: deadline)
        try channel.writeFrame(data, limit: requestLimit, until: deadline)
        return try channel.readFrame(limit: responseLimit, until: deadline)
    }

    // Resolve a window on the main thread. A deferred request uses this
    // connection's worker for evaluation and returns only its UI commit.
    enum Response {
        case ready(Data)
        case deferred(() -> () -> Data)
    }
    private let handler: (Data) -> Response
    private let directory: Directory
    private let name = "\(getpid()).sock"
    private let inode: ino_t
    private let source: DispatchSourceRead
    private let lock = NSLock()
    private var stopped = false
    private var clients = Set<Int32>()

    convenience init(handler: @escaping (Data) -> Data) throws {
        try self.init(planning: { .ready(handler($0)) })
    }

    init(planning: @escaping (Data) -> Response) throws {
        self.handler = planning
        let dir = try Directory()
        directory = dir
        let path = dir.path + "/" + name
        let listener = try Channel()
        Self.lifecycle.lock()
        defer { Self.lifecycle.unlock() }
        guard !Self.bound.contains(path) else { throw Failure.alreadyRunning }
        // Only our own PID's stale socket can be replaced, never another file.
        if try dir.existing(name) != nil, unlinkat(dir.fd, name, 0) != 0 { throw Failure.system("unlink", errno) }
        try listener.address(path, bindServer: true, until: .now())
        guard fchmodat(dir.fd, name, 0o600, AT_SYMLINK_NOFOLLOW) == 0,
              listen(listener.fd, 16) == 0 else {
            let error = Failure.system("listen", errno)
            unlinkat(dir.fd, name, 0)
            throw error
        }
        guard let id = try dir.existing(name) else { throw Failure.unsafePath }
        inode = id
        Self.bound.insert(path)
        source = DispatchSource.makeReadSource(fileDescriptor: listener.fd, queue: DispatchQueue(label: "MSM.live.accept"))
        source.setEventHandler { [weak self] in self?.acceptClients(listener.fd) }
        source.setCancelHandler { withExtendedLifetime(listener) {} }
        source.resume()
    }

    deinit { stop() }

    func stop() {
        Self.lifecycle.lock()
        defer { Self.lifecycle.unlock() }
        lock.lock()
        defer { lock.unlock() }
        if stopped { return }
        stopped = true
        source.cancel()
        for fd in clients { shutdown(fd, SHUT_RDWR) }
        if (try? directory.existing(name)) == inode { unlinkat(directory.fd, name, 0) }
        Self.bound.remove(directory.path + "/" + name)
    }

    private func acceptClients(_ listener: Int32) {
        for _ in 0..<16 {
            let fd = accept(listener, nil, nil)
            if fd < 0 { return }
            guard let channel = try? Channel(fd), (try? channel.verify()) != nil else { continue }
            lock.lock()
            let ready = !stopped && clients.count < 8
            if ready { clients.insert(fd) }
            lock.unlock()
            if ready {
                let deadline = DispatchTime.now() + Self.timeout
                DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                    self?.serve(channel, until: deadline)
                }
            }
        }
    }

    private final class Reply<T> {
        let done = DispatchSemaphore(value: 0)
        var value: T?
    }

    private func serve(_ channel: Channel, until limit: DispatchTime) {
        defer {
            lock.lock()
            clients.remove(channel.fd)
            lock.unlock()
        }
        do {
            let time = try channel.read(8, until: limit).withUnsafeBytes { $0.loadUnaligned(as: UInt64.self).bigEndian }
            let deadline = min(limit, DispatchTime(uptimeNanoseconds: time))
            let request = try channel.readFrame(limit: Self.requestLimit, until: deadline)
            // Recheck the same deadline and connection before committing any
            // deferred configuration. A timed-out client must not edit later.
            func onMain<T>(_ body: @escaping (LiveTransport) -> T) -> T? {
                let reply = Reply<T>()
                DispatchQueue.main.async { [weak self, weak channel, weak reply] in
                    guard let self, let channel, let reply else { return }
                    defer { reply.done.signal() }
                    self.lock.lock()
                    let ready = !self.stopped && DispatchTime.now() < deadline && channel.waitingForReply
                    self.lock.unlock()
                    if ready { reply.value = body(self) }
                }
                guard reply.done.wait(timeout: deadline) == .success else { return nil }
                return reply.value
            }
            guard let response = onMain({ $0.handler(request) }) else { return }
            let result: Data
            switch response {
            case .ready(let data): result = data
            case .deferred(let evaluate):
                let commit = evaluate()
                guard let data = onMain({ _ in commit() }) else { return }
                result = data
            }
            try channel.writeFrame(result, limit: Self.responseLimit, until: deadline)
        } catch {
            // A broken, expired or malformed stream ends here, without retrying a command.
        }
    }
}
