import Foundation
import StarterCore

// The program inside the app that AI tools start. It opens the same files as the app, also while the app is closed.
do {
    try await AppCore().serve()
} catch {
    FileHandle.standardError.write(Data("\(error.localizedDescription)\n".utf8))
    exit(1)
}
