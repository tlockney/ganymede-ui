import Foundation

/// A JupyterHub single-user server named by a remote's URL, and the Hub
/// protocol that signs in to it (#1271): the Hub's own sign-in page shows in
/// a web view (`HubSignInView`), then the page's session asks the Hub for a
/// new API token scoped to this one server. The token is an ordinary one, so
/// the remote works as any token remote does.
///
/// Only Foundation, so the Mac tests cover it too.
struct HubServer: Equatable {
    /// `scheme://host[:port]`, scheme and host in lower case.
    let origin: String
    /// The path before `user/`, always starting and ending with `/`: `/`
    /// for a Hub at the root, `/jupyter/` for one under a prefix. As in the
    /// URL, so percent-encoded.
    let prefix: String
    /// The signed-in user the URL names, decoded.
    let user: String
    /// The named server, decoded; empty for the user's default server.
    let serverName: String

    /// The Hub a server URL belongs to, when the URL is
    /// `<origin><prefix>user/<name>/` or `<origin><prefix>user/<name>/<server>/`
    /// (query, fragment and a missing trailing slash are ignored). Nil for
    /// anything else: other schemes, no host, or a path that isn't that of a
    /// single-user server, such as a notebook or lab URL below it.
    static func parse(_ serverURL: String) -> HubServer? {
        let trimmed = serverURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let parts = URLComponents(string: trimmed),
              let scheme = parts.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = parts.host, !host.isEmpty
        else { return nil }
        let raw = parts.percentEncodedPath.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        let decoded = raw.compactMap { $0.removingPercentEncoding }
        guard decoded.count == raw.count else { return nil }
        let count = decoded.count
        // `user` is the second to last component (no server name) or else
        // the third to last (a named server): `/user/alice/user/` is alice's
        // server named "user", `/user/user/` is the user "user".
        let index: Int
        if count >= 2, decoded[count - 2] == "user" {
            index = count - 2
        } else if count >= 3, decoded[count - 3] == "user" {
            index = count - 3
        } else {
            return nil
        }
        guard !decoded[index + 1].isEmpty else { return nil }
        let before = raw[..<index].joined(separator: "/")
        let prefix = before.isEmpty ? "/" : "/" + before + "/"
        var origin = scheme + "://" + (host.contains(":") ? "[\(host.lowercased())]" : host.lowercased())
        if let port = parts.port { origin += ":\(port)" }
        return HubServer(
            origin: origin, prefix: prefix, user: decoded[index + 1],
            serverName: index + 2 < count ? decoded[index + 2] : "")
    }

    /// The Hub's page that makes API tokens: signed out, the Hub sends the
    /// person to its sign-in and back here.
    var tokenPageURL: URL {
        URL(string: origin + prefix + "hub/token")!
    }

    /// The one server a token made here may reach (JupyterHub scopes):
    /// `access:servers!server=alice/` for the default server, `.../gpu` for
    /// a named one. Not the user's account.
    var scope: String {
        "access:servers!server=\(user)/\(serverName)"
    }

    /// `scheme://host:port` without a path, for showing where the person is
    /// signing in.
    var host: String { origin }

    /// Whether `url` is the Hub's token page: the Hub's scheme, host and
    /// effective port, and exactly `prefix + "hub/token"` (a trailing slash
    /// is fine, a query is ignored). The only page the minting script runs
    /// on.
    func isTokenPage(_ url: URL) -> Bool {
        guard let hub = URL(string: origin),
              let a = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let aScheme = a.scheme?.lowercased(), aScheme == hub.scheme?.lowercased(),
              let aHost = a.host?.lowercased(), aHost == hub.host?.lowercased(),
              Self.effectivePort(scheme: aScheme, port: a.port) == Self.effectivePort(scheme: aScheme, port: hub.port)
        else { return false }
        let path = a.percentEncodedPath
        let token = prefix + "hub/token"
        return path == token || path == token + "/"
    }

    private static func effectivePort(scheme: String, port: Int?) -> Int {
        port ?? (scheme == "https" ? 443 : 80)
    }

    /// What the token is called on the Hub's Token page, so the person can
    /// find and revoke it.
    static func note(deviceName: String) -> String {
        "Ganymede on \(deviceName)"
    }

    /// The body of the function `callAsyncJavaScript` runs in the Hub's
    /// token page, in an isolated world. It gets `prefix`, `note` and
    /// `scope` as variables (never interpolated) and returns `{token}` or
    /// `{status, message}`. Plain `fetch`, nothing WebKit-only.
    ///
    /// It asks the Hub who is signed in (an admin may open another user's
    /// server), then for a token for that user. No `expires_in`: the Hub
    /// applies its own maximum if it has one. The `_xsrf` cookie goes in
    /// `X-XSRFToken`; an older Hub without it gets no header.
    static let mintScript = #"""
    const cookie = document.cookie.match(/(?:^|;\s*)_xsrf=([^;]*)/);
    const headers = {};
    if (cookie) headers["X-XSRFToken"] = cookie[1];
    const failure = async (response) => {
      let message = "";
      try {
        const body = await response.json();
        if (body && typeof body.message === "string") message = body.message;
      } catch (e) {}
      return { status: response.status, message: message };
    };
    try {
      const who = await fetch(prefix + "hub/api/user", { headers: headers, credentials: "same-origin" });
      if (!who.ok) return await failure(who);
      const me = await who.json();
      if (!me || typeof me.name !== "string" || me.name === "") {
        return { message: "The Hub did not say who is signed in." };
      }
      const response = await fetch(prefix + "hub/api/users/" + encodeURIComponent(me.name) + "/tokens", {
        method: "POST",
        headers: Object.assign({ "Content-Type": "application/json" }, headers),
        credentials: "same-origin",
        body: JSON.stringify({ note: note, scopes: [scope] }),
      });
      if (response.status !== 201) return await failure(response);
      const made = await response.json();
      if (made && typeof made.token === "string" && made.token !== "") return { token: made.token };
      return { status: response.status, message: "The Hub's answer had no token." };
    } catch (e) {
      return { message: String((e && e.message) || e) };
    }
    """#
}

/// What the minting script returned.
enum HubTokenResult: Equatable {
    case token(String)
    case failed(status: Int?, message: String)

    static let genericMessage = "The Hub's answer wasn't what a JupyterHub sends."

    /// Reads the script's result: `callAsyncJavaScript` gives the returned
    /// object as `[String: Any]`, numbers as `NSNumber`.
    static func from(_ jsResult: Any?) -> HubTokenResult {
        guard let dict = jsResult as? [String: Any] else {
            return .failed(status: nil, message: genericMessage)
        }
        if let token = dict["token"] as? String, !token.isEmpty {
            return .token(token)
        }
        let status = (dict["status"] as? NSNumber)?.intValue
        let message = dict["message"] as? String
        if status == nil, message == nil {
            return .failed(status: nil, message: genericMessage)
        }
        return .failed(status: status, message: message ?? "")
    }

    /// What to tell the person about a failure.
    static func failureText(status: Int?, message: String) -> String {
        switch status {
        case 403?:
            return "The Hub refused a token for this server. Is it your server, and may you make tokens?"
        case 404?:
            return "This doesn't look like a JupyterHub (no /hub/api)."
        case let status?:
            return message.isEmpty ? "The Hub answered \(status)." : "The Hub answered \(status): \(message)"
        case nil:
            return message.isEmpty ? genericMessage : message
        }
    }

    /// `failureText` of a failure; nil for a token.
    var failureText: String? {
        guard case .failed(let status, let message) = self else { return nil }
        return Self.failureText(status: status, message: message)
    }
}
