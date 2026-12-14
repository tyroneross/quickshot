import Foundation

@main
struct QuickShotMain {
    @MainActor static func main() async {
        if CommandLine.arguments.dropFirst().first == "mcp" {
            await MCPServer().serve()
            exit(0)
        }
        let reply = await CommandRunner().run(Array(CommandLine.arguments.dropFirst()))
        do {
            let data = try JSONSerialization.data(withJSONObject: reply.body, options: [.sortedKeys])
            FileHandle.standardOutput.write(data)
            FileHandle.standardOutput.write(Data([10]))
            exit(reply.exit)
        } catch {
            FileHandle.standardError.write(Data("Could not encode the Quickshot reply: \(error)\n".utf8))
            exit(5)
        }
    }
}
