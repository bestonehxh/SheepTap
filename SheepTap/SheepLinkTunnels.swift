import AppKit
import Darwin

/// Finds the `utun` interfaces SheepLink holds open.
///
/// SheepLink creates its tunnel without a Network Extension, so no network
/// service names it. The kernel does know which process holds a tunnel's
/// control socket, and shows that to other processes of the same user. This
/// needs neither SheepLink's address plan nor its profile, which holds keys.
nonisolated enum SheepLinkTunnels {
    static let bundleID = "com.sheepterm.sheeplink"

    /// Empty when SheepLink is not running or not connected; nil when it is
    /// running but cannot be inspected, as from inside the App Sandbox.
    static func current() -> Set<String>? {
        var result: Set<String> = []
        for app in NSRunningApplication.runningApplications(withBundleIdentifier: bundleID) {
            let pid = app.processIdentifier
            guard pid > 0 else { continue }
            guard let own = tunnels(heldBy: pid) else { return nil }
            result.formUnion(own)
            // The app hands the socket to its helper once connected.
            for child in children(of: pid) {
                // A child may exit between the two calls.
                result.formUnion(tunnels(heldBy: child) ?? [])
            }
        }
        return result
    }

    /// Tunnel names for the control sockets `pid` has open; nil if unreadable.
    static func tunnels(heldBy pid: pid_t) -> Set<String>? {
        let stride = MemoryLayout<proc_fdinfo>.stride
        let needed = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
        guard needed > 0 else { return nil }
        var fds = [proc_fdinfo](repeating: proc_fdinfo(), count: Int(needed) / stride)
        let filled = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, &fds, Int32(fds.count * stride))
        guard filled > 0 else { return nil }

        var result: Set<String> = []
        for fd in fds.prefix(Int(filled) / stride) where fd.proc_fdtype == UInt32(PROX_FDTYPE_SOCKET) {
            var info = socket_fdinfo()
            let size = Int32(MemoryLayout<socket_fdinfo>.size)
            guard proc_pidfdinfo(pid, fd.proc_fd, PROC_PIDFDSOCKETINFO, &info, size) == size,
                  info.psi.soi_kind == Int32(SOCKINFO_KERN_CTL) else { continue }
            let control = info.psi.soi_proto.pri_kern_ctl
            let name = withUnsafeBytes(of: control.kcsi_name) {
                String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self)
            }
            if let tunnel = tunnelName(control: name, unit: control.kcsi_unit) { result.insert(tunnel) }
        }
        return result
    }

    /// Control units count from 1, interface names from 0.
    static func tunnelName(control: String, unit: UInt32) -> String? {
        guard control == "com.apple.net.utun_control", unit > 0 else { return nil }
        return "utun\(unit - 1)"
    }

    private static func children(of pid: pid_t) -> [pid_t] {
        var pids = [pid_t](repeating: 0, count: 64)
        let count = proc_listchildpids(pid, &pids, Int32(pids.count * MemoryLayout<pid_t>.stride))
        return pids.prefix(max(0, Int(count))).filter { $0 > 0 }
    }
}
