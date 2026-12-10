// Prints the CGWindowID of the on-screen UTM window titled "macOS" (or the title in argv[1]).
// Runs on the development Mac; run-recorded.sh uses the ID to screenshot and record the VM
// window. Reading other apps' window titles needs the Screen Recording permission of the
// calling terminal; without it no title matches and the tool exits 1.
// Exit: 0 printed an ID; 1 no such window; 2 bad arguments.
//
// Build: swiftc -O -target arm64-apple-macos26 scripts/vm/window-id.swift -o <out>

import AppKit
import CoreGraphics

let ownerName = "UTM"
let ownerBundleID = "com.utmapp.UTM"

guard CommandLine.arguments.count <= 2 else {
    FileHandle.standardError.write(Data("usage: window-id [TITLE]\n".utf8))
    exit(2)
}

let title = CommandLine.arguments.count == 2 ? CommandLine.arguments[1] : "macOS"

let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
guard let windows = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] else {
    exit(1)
}

for window in windows {
    // Layer 0 is a normal window; menus, the Dock and overlays sit on other layers.
    guard window[kCGWindowOwnerName as String] as? String == ownerName,
          window[kCGWindowName as String] as? String == title,
          window[kCGWindowLayer as String] as? Int == 0,
          let number = window[kCGWindowNumber as String] as? Int,
          let pid = window[kCGWindowOwnerPID as String] as? Int32,
          NSRunningApplication(processIdentifier: pid)?.bundleIdentifier == ownerBundleID
    else { continue }
    print(number)
    exit(0)
}

exit(1)
