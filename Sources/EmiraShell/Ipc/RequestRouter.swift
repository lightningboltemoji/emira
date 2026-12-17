import Foundation
import EmiraCore
import EmiraProtocol

public enum RequestRouter {

    @MainActor
    public static func reply(to request: Request, from runtime: Runtime,
                             desktop: DesktopPublisher,
                             presentation: PresentationPublisher) -> Reply {
        switch request.command {
        case .debug(.state):
            do {
                return .state(json: try stateJSON(runtime.state))
            } catch {
                return .failed(.internalError("could not render the state dump: \(error)"))
            }

        // The first line of the stream; the server keeps the connection for the rest.
        case .watch(.desktop):
            return desktop.snapshot(runtime.state)
        case .watch(.presentation):
            return presentation.snapshot()

        default:
            // Asked of the state the command would reduce against: none runs in between.
            if let reason = Engine.refusal(of: request.command, in: runtime.state) {
                return .failed(.refused(reason))
            }
            runtime.sink(.command(request.command))
            return .ok
        }
    }

    /// Pretty-printed: the reply's encoder escapes the newlines, so it still travels as one line.
    public static func stateJSON(_ state: State) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return String(decoding: try encoder.encode(state), as: UTF8.self)
    }
}
