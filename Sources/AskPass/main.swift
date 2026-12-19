import Foundation

// portvault-askpass: invoked by ssh / ssh-keygen as `$SSH_ASKPASS "<prompt>"`.
//
// The prompt is relayed to the running PortVault app over a user-only Unix socket and
// whatever the user answered in the app's dialog is printed here. Nothing is stored.

setvbuf(stdout, nil, _IONBF, 0)

struct Request: Codable {
    let prompt: String
    let session: String?
    let pid: Int32
}

struct Reply: Codable {
    let text: String?
    let cancel: Bool
}

/// An empty answer makes ssh treat the prompt as cancelled.
func giveUp() -> Never {
    print("")
    exit(1)
}

func readExactly(_ descriptor: Int32, count: Int) -> Data? {
    var buffer = [UInt8](repeating: 0, count: count)
    var offset = 0
    while offset < count {
        let received = buffer.withUnsafeMutableBytes { read(descriptor, $0.baseAddress!.advanced(by: offset), count - offset) }
        if received <= 0 { return nil }
        offset += received
    }
    return Data(buffer)
}

func sendAll(_ descriptor: Int32, _ data: Data) -> Bool {
    let bytes = [UInt8](data)
    var offset = 0
    while offset < bytes.count {
        let count = bytes.withUnsafeBytes { send(descriptor, $0.baseAddress!.advanced(by: offset), bytes.count - offset, 0) }
        if count <= 0 { return false }
        offset += count
    }
    return true
}

let environment = ProcessInfo.processInfo.environment
guard let socketPath = environment["PORTVAULT_ASKPASS_SOCKET"], !socketPath.isEmpty else { giveUp() }

let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
guard descriptor >= 0 else { giveUp() }
defer { close(descriptor) }

var address = sockaddr_un()
address.sun_family = sa_family_t(AF_UNIX)
let pathBytes = Array(socketPath.utf8CString)
guard pathBytes.count <= MemoryLayout.size(ofValue: address.sun_path) else { giveUp() }
withUnsafeMutableBytes(of: &address.sun_path) { buffer in
    for (index, byte) in pathBytes.enumerated() { buffer[index] = UInt8(bitPattern: byte) }
}
let connected = withUnsafePointer(to: &address) {
    $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(descriptor, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
}
guard connected == 0 else { giveUp() }

let request = Request(
    prompt: CommandLine.arguments.dropFirst().joined(separator: " "),
    session: environment["PORTVAULT_ASKPASS_SESSION"],
    pid: getppid()
)
guard let payload = try? JSONEncoder().encode(request) else { giveUp() }

var length = UInt32(payload.count).bigEndian
var message = Data(bytes: &length, count: 4)
message.append(payload)
guard sendAll(descriptor, message) else { giveUp() }

// No timeout on the reply: the user may need a while to type a passphrase.
// If the app quits, the socket closes and we give up instead of hanging.
guard let head = readExactly(descriptor, count: 4) else { giveUp() }
let bytes = [UInt8](head)
let replyLength = Int(bytes[0]) << 24 | Int(bytes[1]) << 16 | Int(bytes[2]) << 8 | Int(bytes[3])
guard replyLength > 0, replyLength <= 1 << 20,
      let body = readExactly(descriptor, count: replyLength),
      let reply = try? JSONDecoder().decode(Reply.self, from: body) else { giveUp() }

print(reply.cancel ? "" : (reply.text ?? ""))
exit(0)
