import Foundation
// Testing only, for a Murmur started with --debug-requests:
//   ask-murmur open youtube and search for lofi     runs it as if said with Space + ↓
//   ask-murmur --survey "T3 Code"                    lists what it could click by name in that app
//   ask-murmur --record /tmp/demo.mov | stop         records the screen (Murmur's own Screen Recording permission)
var words = Array(CommandLine.arguments.dropFirst())
var name = "app.murmur.debug.request"
if words.first == "--survey" { name = "app.murmur.debug.survey"; words.removeFirst() }
// ask-murmur --record /path/demo.mov   starts recording the screen; ask-murmur --record stop
if words.first == "--record" { name = "app.murmur.debug.record"; words.removeFirst() }
DistributedNotificationCenter.default().postNotificationName(.init(name), object: words.joined(separator: " "), userInfo: nil, deliverImmediately: true)
