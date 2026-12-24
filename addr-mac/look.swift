import AppKit

let pid = Int32(CommandLine.arguments[1])!, picture = CommandLine.arguments[2]
NSRunningApplication(processIdentifier: pid)?.activate(options: [.activateAllWindows])
Thread.sleep(forTimeInterval: 0.6)
let listed = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as! [[String: Any]]
func bounds(_ w: [String: Any]) -> CGRect { CGRect(dictionaryRepresentation: w[kCGWindowBounds as String] as! CFDictionary)! }
let own = listed.filter { ($0[kCGWindowOwnerPID as String] as? Int32) == pid && ($0[kCGWindowLayer as String] as? Int) == 0 && bounds($0).height > 300 }
let wanted = own.first { ($0[kCGWindowName as String] as? String) == "Settings" } ?? own.min { bounds($0).width < bounds($1).width }
guard let window = wanted else { print("{\"lines\":[],\"windows\":\(own.count)}"); exit(0) }
let frame = bounds(window)
let shot = Process()
shot.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
shot.arguments = ["-x", "-o", "-l\(window[kCGWindowNumber as String] as! Int)", picture]
try shot.run()
shot.waitUntilExit()
print("{\"width\":\(frame.width),\"height\":\(frame.height)}")
