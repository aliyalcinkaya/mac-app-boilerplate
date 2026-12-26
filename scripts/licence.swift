// The tool behind scripts/licence, which compiles it.
import Foundation
import ShellCore
import ShellLicence

let environment = ProcessInfo.processInfo.environment
let keyFile = URL(filePath: environment["LICENCE_KEY_FILE"]!).standardizedFileURL
let settings = environment["SETTINGS_FILE"] ?? "App.env"
var arguments = Array(CommandLine.arguments.dropFirst())

let usage = "usage: scripts/licence keys | issue \"Buyer name\" [--updates-until 2027-12-31] [--expires 2027-12-31] | verify <licence key>"
func stop(_ message: String) -> Never { FileHandle.standardError.write(Data("error: \(message)\n".utf8)); exit(1) }

/// The last second of that day, where you are.
func option(_ name: String) -> Date? {
    guard let at = arguments.firstIndex(of: name) else { return nil }
    guard at + 1 < arguments.count else { stop("\(name) needs a date such as 2027-12-31.") }
    let text = arguments[at + 1], format = DateFormatter()
    format.locale = Locale(identifier: "en_US_POSIX"); format.dateFormat = "yyyy-MM-dd"; format.isLenient = false
    guard let day = format.date(from: text), format.string(from: day) == text else { stop("\(text) is not a date such as 2027-12-31.") }
    arguments.removeSubrange(at...at + 1)
    let end = Calendar.current.date(byAdding: .day, value: 1, to: day)! - 1
    guard end > .now else { stop("\(text) is in the past.") }
    return end
}

do {
    switch arguments.first {
    case "keys" where arguments.count == 1:
        let folder = keyFile.deletingLastPathComponent()
        let repo = URL(filePath: environment["REPO"]!).resolvingSymlinksInPath().path + "/"
        guard !(folder.resolvingSymlinksInPath().path + "/").hasPrefix(repo) else { stop("The private key must stay outside this repo.") }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        // Fails when the file exists, so a key that customers rely on is never replaced.
        let file = open(keyFile.path, O_WRONLY | O_CREAT | O_EXCL, 0o600)
        guard file >= 0 else {
            stop(errno == EEXIST ? "There is a private key already: \(keyFile.path). A new one would make every issued licence invalid." : "Could not write \(keyFile.path).")
        }
        let pair = LicenceKeys.makeKeyPair()
        try FileHandle(fileDescriptor: file, closeOnDealloc: true).write(contentsOf: Data(pair.privateKey.utf8))
        print("""
            The private key is in \(keyFile.path). Back it up somewhere safe and never commit it.

            Put this in \(settings):
            LICENCE_PUBLIC_KEY="\(pair.publicKey)"
            """)
    case "issue":
        let updates = option("--updates-until"), expires = option("--expires")
        guard arguments.count == 2, !arguments[1].hasPrefix("-"), !arguments[1].trimmingCharacters(in: .whitespaces).isEmpty else { stop(usage) }
        guard let key = try? String(contentsOf: keyFile, encoding: .utf8) else { stop("There is no private key in \(keyFile.path). Run: scripts/licence keys") }
        let licence = try LicenceKeys.issue(Licence(name: arguments[1], updatesUntil: updates, expires: expires), privateKey: key)
        // Catches a public key that belongs to another pair before a customer does.
        guard let known = environment["LICENCE_PUBLIC_KEY"], !known.isEmpty else { stop("LICENCE_PUBLIC_KEY is empty in \(settings), so the app would not accept this key.") }
        guard (try? LicenceKeys.verify(licence, publicKey: known)) != nil else { stop("LICENCE_PUBLIC_KEY in \(settings) does not belong to \(keyFile.path).") }
        print(licence)
    case "verify" where arguments.count == 2:
        let licence = try LicenceKeys.verify(arguments[1], publicKey: environment["LICENCE_PUBLIC_KEY"] ?? "")
        func day(_ date: Date?, _ none: String) -> String { date?.formatted(date: .long, time: .omitted) ?? none }
        print("Name           \(licence.name)\nIssued         \(day(licence.issued, ""))\nUpdates until  \(day(licence.updatesUntil, "always"))\nExpires        \(day(licence.expires, "never"))")
        if let expires = licence.expires, expires <= .now { stop("This licence has expired.") }
    default:
        stop(usage)
    }
} catch { stop((error as? ShellError)?.message ?? error.localizedDescription) }
