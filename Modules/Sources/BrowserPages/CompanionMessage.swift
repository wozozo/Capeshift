import CommandAPI
import Foundation

/// What the Raycast Companion extension sends. It speaks JSON-RPC 2.0. The protocol isn’t documented; this follows
/// version 2.0.3.
enum CompanionMessage {
    /// The extension uses numbers or strings as IDs, and expects the same one back.
    case request(id: Any, method: String)
    /// The user switched to a window or tab of this browser.
    case focused
    case reply(id: String, Result<String, Failure>)

    /// Returns nil for anything Capeshift has no use for.
    init?(_ data: Data) {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        if let method = object["method"] as? String {
            if let id = object["id"], !(id is NSNull) {
                self = .request(id: id, method: method)
            } else if method == "browserDidFocus" {
                self = .focused
            } else {
                return nil
            }
            return
        }
        guard let id = object["id"] as? String else { return nil }
        if let error = object["error"] as? [String: Any] {
            self = .reply(id: id, .failure(.message(error["message"] as? String ?? "The browser couldn’t read the page.")))
        } else {
            let content = (object["result"] as? [String: Any])?["content"] as? String ?? ""
            let empty = content.allSatisfy(\.isWhitespace)
            self = .reply(id: id, empty ? .failure(.message("This page has no text to read.")) : .success(content))
        }
    }

    /// Asks for the text of the active tab. The extension also runs scripts and reads the history on request, which
    /// Capeshift never asks for.
    static func readPage(id: String) throws -> Data {
        try encode(["id": id, "method": "getTab", "params": ["fields": ["content"], "format": "markdown"]])
    }

    static func answer(id: Any, method: String) throws -> Data {
        switch method {
        case "whoami": try encode(["id": id, "result": [String: Any]()])
        // Keeps the extension awake.
        case "ping": try encode(["id": id, "result": ["message": "pong"]])
        default: try encode(["id": id, "error": ["code": -32601, "message": "Method not found"]])
        }
    }

    private static func encode(_ body: [String: Any]) throws -> Data {
        try JSONSerialization.data(withJSONObject: body.merging(["jsonrpc": "2.0"]) { $1 })
    }
}
