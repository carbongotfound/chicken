import CryptoKit
import Foundation
import Network

/// What the Mac mini relay and the MacBook agent agree on: the Bonjour name, the signed message format, and LAN-only rules.
enum Remote {
    static let service = "_chickenremote._tcp"
    static let maxAge = 30 // seconds a signed command stays valid

    static func sign(ts: Int, nonce: String, body: String) -> String {
        let mac = HMAC<SHA256>.authenticationCode(for: Data("\(ts)\n\(nonce)\n\(body)".utf8), using: SymmetricKey(data: Data(sharedKey.utf8)))
        return Data(mac).base64EncodedString()
    }

    static func verify(_ e: Envelope) -> Bool {
        guard let sig = Data(base64Encoded: e.sig) else { return false }
        return HMAC<SHA256>.isValidAuthenticationCode(sig, authenticating: Data("\(e.ts)\n\(e.nonce)\n\(e.body)".utf8),
                                                      using: SymmetricKey(data: Data(sharedKey.utf8)))
    }

    static func envelope(_ body: String) -> Envelope {
        let ts = Int(Date().timeIntervalSince1970), nonce = UUID().uuidString
        return Envelope(ts: ts, nonce: nonce, body: body, sig: sign(ts: ts, nonce: nonce, body: body))
    }

    /// Only machines on this network (private, link-local or loopback addresses) may connect.
    static func isLocal(_ endpoint: NWEndpoint) -> Bool {
        guard case let .hostPort(host, _) = endpoint else { return false }
        switch host {
        case let .ipv4(a): return isPrivate(v4: [UInt8](a.rawValue))
        case let .ipv6(a):
            let b = [UInt8](a.rawValue)
            guard b.count == 16 else { return false }
            if b[0] == 0xfe && (b[1] & 0xc0) == 0x80 { return true }       // fe80::/10 link-local
            if (b[0] & 0xfe) == 0xfc { return true }                        // fc00::/7 unique local
            if b[0..<15].allSatisfy({ $0 == 0 }) && b[15] == 1 { return true } // ::1
            if b[0..<10].allSatisfy({ $0 == 0 }) && b[10] == 0xff && b[11] == 0xff { return isPrivate(v4: Array(b[12..<16])) }
            return false
        default: return false
        }
    }

    static func isPrivate(v4 b: [UInt8]) -> Bool {
        guard b.count == 4 else { return false }
        return b[0] == 10 || b[0] == 127 || (b[0] == 172 && (16...31).contains(b[1])) || (b[0] == 192 && b[1] == 168) || (b[0] == 169 && b[1] == 254)
    }
}

struct Envelope: Codable { var ts: Int; var nonce: String; var body: String; var sig: String }

/// One action on the MacBook. Coordinates are pixels of the last screenshot.
struct Command: Codable {
    var cmd: String            // screenshot, click, move, drag, scroll, type, key, open, info
    var x: Double? = nil, y: Double? = nil, x2: Double? = nil, y2: Double? = nil
    var button: String? = nil  // left (default) or right
    var count: Int? = nil      // 2 for a double click
    var dy: Int? = nil         // scroll lines, positive is down
    var text: String? = nil    // for type, key ("cmd+shift+g") and open (an app name)
}

struct Reply: Codable {
    var ok: Bool
    var error: String? = nil
    var png: String? = nil     // base64, screenshot only
    var width: Int? = nil, height: Int? = nil
    var info: String? = nil
}

/// Newline-framed messages over a TCP connection.
final class Lines {
    let conn: NWConnection
    private var buf = Data()
    init(_ conn: NWConnection) { self.conn = conn }

    func read(_ done: @escaping (Data?) -> Void) {
        if let i = buf.firstIndex(of: 10) {
            let line = Data(buf[buf.startIndex..<i])
            buf = Data(buf[buf.index(after: i)...])
            done(line)
            return
        }
        conn.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { [self] data, _, eof, error in
            if let data, !data.isEmpty { buf.append(data); read(done); return }
            if eof || error != nil { done(nil) } else { read(done) }
        }
    }

    func send(_ data: Data) { conn.send(content: data + Data([10]), completion: .contentProcessed { _ in }) }
}
