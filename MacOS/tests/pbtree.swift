// A parent with a unique executable name for the signed process-tree tests. Keep it alive until
// the command exits, so macOS can report the live parent link when the command opens a socket.
import Foundation

let command = Process()
command.executableURL = URL(fileURLWithPath: CommandLine.arguments[1])
command.arguments = Array(CommandLine.arguments.dropFirst(2))
try command.run()
command.waitUntilExit()
exit(command.terminationStatus)
