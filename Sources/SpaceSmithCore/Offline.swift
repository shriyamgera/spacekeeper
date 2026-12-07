import Foundation

// The kernel's own switch: after this call the process, and anything it starts,
// cannot open an internet connection. There is no way to switch it back on.
@_silgen_name("sandbox_init")
private func c_sandbox_init(_ profile: UnsafePointer<CChar>, _ flags: UInt64,
                            _ error: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>) -> Int32

public enum Offline {
    /// Cut this process off from every network. Returns false if macOS refused.
    public static func lock() -> Bool {
        var error: UnsafeMutablePointer<CChar>?
        return c_sandbox_init("no-internet", 1, &error) == 0
    }

    /// Reading a file must not change when it was last opened, and must not make
    /// iCloud download a file that is only a placeholder on this Mac.
    public static func readQuietly() {
        // IOPOL_TYPE_VFS_ATIME_UPDATES = 2, IOPOL_SCOPE_PROCESS = 0, OFF = 1
        _ = setiopolicy_np(2, 0, 1)
        // IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES = 3, IOPOL_SCOPE_PROCESS = 0, OFF = 1
        _ = setiopolicy_np(3, 0, 1)
    }

    /// Try to reach a port on this Mac. Used by the checks to prove the lock holds.
    public static func canConnect(port: UInt16) -> Bool {
        let s = socket(AF_INET, SOCK_STREAM, 0)
        guard s >= 0 else { return false }
        defer { close(s) }
        var a = sockaddr_in()
        a.sin_family = sa_family_t(AF_INET)
        a.sin_port = port.bigEndian
        a.sin_addr.s_addr = inet_addr("127.0.0.1")
        return withUnsafePointer(to: &a) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(s, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        } == 0
    }
}
