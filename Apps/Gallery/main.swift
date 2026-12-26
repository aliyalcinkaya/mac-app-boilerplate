import AppKit
import ShellCore
import ShellUI

// Kept here, because NSApplication holds its delegate weakly.
ShellLog.configure(identity: Demo.app.identity)
let delegate = ShellAppDelegate(Demo.app)
NSApplication.shared.delegate = delegate
#if DEBUG
let testChannel = openTestChannel(delegate)
#endif
NSApplication.shared.run()
