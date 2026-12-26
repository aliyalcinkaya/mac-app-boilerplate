import Darwin
import Foundation

/// Who started this program. Anyone can set environment variables, so they do not say whether the app's own chat did.
enum ProcessTree {
    /// True when the app whose bundle holds this helper started the tool that started it. Anything that can't be read counts as no.
    static func isStartedByOwnApp(_ bundle: Bundle = .main) -> Bool {
        guard bundle.bundleURL.pathExtension == "app", let name = bundle.infoDictionary?["CFBundleExecutable"] as? String else { return false }
        return isBelow(bundle.bundleURL.appending(path: "Contents/MacOS/\(name)"))
    }

    /// Whether `program` is the parent of the process, or the parent of its parent, and so on.
    static func isBelow(_ program: URL, pid: pid_t = getpid()) -> Bool {
        guard let wanted = realPath(program.path) else { return false }
        var seen: Set<pid_t> = [], pid = pid
        while let parent = parent(of: pid), parent > 1, seen.insert(parent).inserted {
            if path(of: parent).flatMap(realPath) == wanted { return true }
            pid = parent
        }
        return false
    }

    private static func parent(of pid: pid_t) -> pid_t? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
        return pid_t(info.pbi_ppid)
    }

    private static func path(of pid: pid_t) -> String? {
        var buffer = [UInt8](repeating: 0, count: 4 * Int(MAXPATHLEN))
        let length = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        return length > 0 ? String(decoding: buffer.prefix(Int(length)), as: UTF8.self) : nil
    }

    private static func realPath(_ path: String) -> String? {
        guard let real = realpath(path, nil) else { return nil }
        defer { free(real) }
        return String(cString: real)
    }
}
