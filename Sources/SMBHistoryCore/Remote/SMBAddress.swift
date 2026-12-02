import Foundation
import dnssd

/// Turns the server of a share's remount URL into addresses to connect to.
enum SMBAddress {
    /// Numeric addresses with their port, as the connection takes them: "192.0.2.1:445", "[fe80::1%en0]:445".
    /// The first one to accept a connection comes first, then the rest in the system's order of preference;
    /// a server often has addresses that do not answer. Empty when the name does not resolve.
    ///
    /// Finder names a server found by browsing as its Bonjour service ("NAS._smb._tcp.local"), which is not
    /// a host name: that is resolved to the service's host and port first.
    static func candidates(host: String, port: Int?) -> [String] {
        var host = host
        var port = port ?? 445
        if let range = host.range(of: "._smb._tcp.") {
            let instance = String(host[..<range.lowerBound])
            let domain = String(host[range.upperBound...])
            guard let service = resolveService(instance: instance, domain: domain) else { return [] }
            host = service.host
            port = service.port
        }
        var hints = addrinfo()
        hints.ai_socktype = SOCK_STREAM
        var list: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, String(port), &hints, &list) == 0 else { return [] }
        defer { freeaddrinfo(list) }
        var result: [String] = []
        var sockets: [Int32] = []
        var next = list
        while let info = next {
            next = info.pointee.ai_next
            var name = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(info.pointee.ai_addr, info.pointee.ai_addrlen, &name, socklen_t(name.count), nil, 0, NI_NUMERICHOST) == 0
            else { continue }
            let address = String(cString: name)
            let text = info.pointee.ai_family == AF_INET6 ? "[\(address)]:\(port)" : "\(address):\(port)"
            guard !result.contains(text) else { continue }
            result.append(text)
            // A connect in flight to each; -1 where not even that could be started.
            let descriptor = socket(info.pointee.ai_family, SOCK_STREAM, 0)
            if descriptor >= 0 {
                _ = fcntl(descriptor, F_SETFL, O_NONBLOCK)
                _ = connect(descriptor, info.pointee.ai_addr, info.pointee.ai_addrlen)
            }
            sockets.append(descriptor)
        }
        defer { for descriptor in sockets where descriptor >= 0 { close(descriptor) } }
        if result.count > 1, let first = firstConnected(sockets) { result.insert(result.remove(at: first), at: 0) }
        return result
    }

    /// The index of the first socket whose connect succeeds within `timeout`; nil when none does.
    private static func firstConnected(_ sockets: [Int32], timeout: TimeInterval = 3) -> Int? {
        var pending = sockets.indices.filter { sockets[$0] >= 0 }
        let deadline = Date().addingTimeInterval(timeout)
        while !pending.isEmpty, Date() < deadline {
            var descriptors = pending.map { pollfd(fd: sockets[$0], events: Int16(POLLOUT), revents: 0) }
            guard poll(&descriptors, nfds_t(descriptors.count), 100) >= 0 else { return nil }
            var failed: [Int] = []
            for (position, descriptor) in descriptors.enumerated() where descriptor.revents != 0 {
                var error: Int32 = 0
                var length = socklen_t(MemoryLayout<Int32>.size)
                getsockopt(descriptor.fd, SOL_SOCKET, SO_ERROR, &error, &length)
                if error == 0, descriptor.revents & Int16(POLLOUT) != 0 { return pending[position] }
                failed.append(pending[position])
            }
            pending.removeAll(where: failed.contains)
        }
        return nil
    }

    private final class Resolved {
        var host: String?
        var port = 0
    }

    private static func resolveService(instance: String, domain: String, timeout: TimeInterval = 5) -> (host: String, port: Int)? {
        let resolved = Resolved()
        var ref: DNSServiceRef?
        let callback: DNSServiceResolveReply = { _, _, _, error, _, target, port, _, _, context in
            guard error == kDNSServiceErr_NoError, let target, let context else { return }
            let resolved = Unmanaged<Resolved>.fromOpaque(context).takeUnretainedValue()
            resolved.host = String(cString: target)
            resolved.port = Int(UInt16(bigEndian: port))
        }
        let context = Unmanaged.passUnretained(resolved).toOpaque()
        guard DNSServiceResolve(&ref, 0, 0, instance, "_smb._tcp", domain, callback, context) == kDNSServiceErr_NoError,
            let ref
        else { return nil }
        defer { DNSServiceRefDeallocate(ref) }
        var descriptor = pollfd(fd: DNSServiceRefSockFD(ref), events: Int16(POLLIN), revents: 0)
        let deadline = Date().addingTimeInterval(timeout)
        while resolved.host == nil, Date() < deadline {
            if poll(&descriptor, 1, 250) > 0, DNSServiceProcessResult(ref) != kDNSServiceErr_NoError { break }
        }
        return resolved.host.map { ($0, resolved.port) }
    }
}
