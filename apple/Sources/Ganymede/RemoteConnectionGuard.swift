#if os(macOS)
import AppKit
import Foundation

/// Asks before the Mac app ends other devices' work (#1384, #782): quitting
/// stops the app's own server, and turning off tailnet sharing restarts it,
/// and either disconnects every device using this Mac's notebooks and stops
/// their kernels. The server counts those devices in `/api/status` as
/// `remote_connections` (open WebSockets from non-loopback peers,
/// ganymede#1135). A server without the field, a request that fails or is
/// slow, and a count of 0 all mean no prompt: the app quits or turns sharing
/// off as before.
enum RemoteConnectionGuard {
    /// What the person is about to do.
    enum Action: Equatable, Sendable {
        case quit
        case turnOffSharing

        /// The second line of the prompt.
        var detail: String {
            switch self {
            case .quit: "Quitting disconnects them and stops their kernels."
            case .turnOffSharing: "Turning off sharing disconnects them and stops their kernels."
            }
        }

        /// The button that goes ahead.
        var proceedTitle: String {
            switch self {
            case .quit: "Quit"
            case .turnOffSharing: "Turn Off"
            }
        }
    }

    /// How long the app waits for the server's answer before it goes ahead
    /// without asking: quitting must not hang on a stuck server.
    static let timeout: TimeInterval = 1

    private struct Status: Decodable {
        let remote_connections: Int?
    }

    /// `remote_connections` from an `/api/status` body; nil when the body
    /// isn't a JSON object, the field is missing (an older server), or it
    /// isn't a non-negative integer (a string, a fraction, a bool, `null`).
    static func remoteConnections(status: Data) -> Int? {
        guard let count = (try? JSONDecoder().decode(Status.self, from: status))?.remote_connections,
              count >= 0
        else { return nil }
        return count
    }

    /// The prompt's first line; nil when nobody else is connected, so there
    /// is nothing to ask.
    static func message(connections: Int) -> String? {
        switch connections {
        case ..<1: nil
        case 1: "1 device is using this Mac’s notebooks."
        default: "\(connections) devices are using this Mac’s notebooks."
        }
    }

    /// Asks the server how many other devices are connected; nil when it
    /// can't say (no server, an old one, an error or the timeout).
    static func fetchConnections(
        from endpoint: ServerEndpoint,
        data: (URLRequest) async throws -> (Data, URLResponse) = { try await URLSession.shared.data(for: $0) }
    ) async -> Int? {
        var request = endpoint.request("api/status")
        request.timeoutInterval = timeout
        guard let (body, response) = try? await data(request),
              (response as? HTTPURLResponse)?.statusCode == 200
        else { return nil }
        return remoteConnections(status: body)
    }

    /// True when `action` may go ahead: nobody else is connected, the app
    /// can't tell, or the person chose to proceed.
    @MainActor
    static func confirm(_ action: Action, endpoint: ServerEndpoint?) async -> Bool {
        guard let endpoint,
              let count = await fetchConnections(from: endpoint),
              let message = message(connections: count)
        else { return true }
        return ask(message: message, action: action)
    }

    @MainActor
    private static func ask(message: String, action: Action) -> Bool {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = message
        alert.informativeText = action.detail
        let proceed = alert.addButton(withTitle: action.proceedTitle)
        let cancel = alert.addButton(withTitle: "Cancel")
        // This ends other people's work, not only the person's own, so Return
        // cancels: going ahead takes a deliberate click. (NSAlert gives
        // Escape to the button titled "Cancel".)
        proceed.keyEquivalent = ""
        proceed.hasDestructiveAction = true
        cancel.keyEquivalent = "\r"
        return alert.runModal() == .alertFirstButtonReturn
    }
}
#endif
