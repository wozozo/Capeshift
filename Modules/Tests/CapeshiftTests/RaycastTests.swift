import AppKit
import Carbon
import CryptoKit
import XCTest

@testable import RaycastImport

final class RaycastTests: XCTestCase {
    func testRaycastImport() throws {
        func hotkey(_ code: Int, _ modifiers: String...) -> String {
            let names = modifiers.map { #"{"modifier":"\#($0)"}"# }.joined(separator: ",")
            return #"{"kind":{"type":"SingleStep","shortcut":{"modifiers":[\#(names)],"key":{"type":"LayoutIndependent","code":\#(code)}}}}"#
        }
        func command(_ id: String, _ hotkey: String, enabled: Bool = true) -> String {
            #"{"id":"\#(id)","enabled":\#(enabled),"macosHotkey":\#(hotkey)}"#
        }
        let window = "c:r:window-management::-::"
        let commands = [
            command(window + "leftHalf", hotkey(kVK_LeftArrow, "Ctrl", "Alt")),
            command(window + "firstTwoThird", hotkey(kVK_ANSI_E, "Ctrl", "Alt")),
            command(window + "makeLarger", hotkey(kVK_ANSI_Equal, "Ctrl", "Alt")),
            command(window + "center", hotkey(kVK_ANSI_C, "Ctrl"), enabled: false),
            command(window + "restore", #"{"kind":{"type":"DoubleTap","modifier":{"modifier":"Shift"}}}"#),
            command("c:r:applications::*::application::=::/Applications/Editor.app", hotkey(kVK_ANSI_8, "Shift", "Meta")),
            command("c:r:clipboard-history::-::history", hotkey(kVK_ANSI_C, "Alt", "Meta")),
            #"{"unknown":1}"#,
        ].joined(separator: ",")
        let space = #"{"kind":{"type":"SingleStep","shortcut":{"modifiers":[{"modifier":"Alt"}],"key":{"type":"LayoutDependent","keyType":{"type":"Character","equivalent":" "}}}}}"#
        let json = #"""
            {"snippets":{"snippets":[{"title":"Mail","text":"a@example.com","keyword":";mail"},{"title":"broken"},{"title":"Plain","text":"x"}]},
            "quicklinks":{"schemaVersion":1,"quicklinks":[
            {"id":"AB-1","name":"GitHub","link":"https://github.com/{argument}","openWith":"/Applications/Editor.app"},
            {"id":"broken"},{"id":"ab-2","name":"Docs","link":"https://docs.example"}]},
            "settings":{"general":{"globalHotkey":\#(space),"enforcedInputSourceId":"com.apple.keylayout.ABC"},"commands":[{"id":"c:r:quicklinks::*::quicklink::=::ab-1","enabled":true,"alias":"gh"},\#(commands)],
            "internalExtensions":[{"id":"e:r:snippets","enabled":true,"meta":{"autoExpansionEnabled":true,"disabledApplications":[]}},
            {"id":"e:r:clipboard-history","enabled":true,"meta":{"disabledApplications":[{"os":"macos","raycastAppId":"/Applications/Secret.app"},{"os":"windows","raycastAppId":"x"}]}}]}}
            """#
        func gzip(_ text: String) throws -> Data {
            let body = Data(text.utf8)
            let header = Data([0x1F, 0x8B, 8, 0, 0, 0, 0, 0, 0, 0x13])
            return header + (try (body as NSData).compressed(using: .zlib) as Data) + Data(count: 8)
        }
        func file(_ header: String, _ payload: Data) throws -> Data {
            let header = try gzip(header)
            return Data("RAYCFG3\n".utf8) + withUnsafeBytes(of: UInt32(header.count).littleEndian) { Data($0) } + header + payload
        }
        let iv = Data((0..<16).map { UInt8($0) })
        let salt = Data((16..<32).map { UInt8($0) })
        func hex(_ data: Data) -> String { data.map { String(format: "%02x", $0) }.joined() }
        // Python’s hashlib.scrypt gave this key for the password and salt, so opening the file also checks ours.
        let key = SymmetricKey(data: try XCTUnwrap(Data(base64Encoded: "OAUCypKoJevqXxAJb40P7vE5CdkprO4VtZ8TRs2BraA=")))
        let box = try AES.GCM.seal(try gzip(json), using: key, nonce: AES.GCM.Nonce(data: iv))
        let data = try file(
            #"{"schemaVersion":3,"encryption":{"iv":"\#(hex(iv))","salt":"\#(hex(salt))"}}"#, box.ciphertext + box.tag)

        let locked = try RayconfigFile(data)
        XCTAssertTrue(locked.encrypted)
        let export = try locked.open(password: "secret pass")
        XCTAssertEqual(export.snippets.map(\.name), ["Mail", "Plain"])
        XCTAssertEqual(export.snippets.map(\.keyword), [";mail", nil])
        XCTAssertEqual(
            export.quicklinks,
            [
                .init(name: "GitHub", link: "https://github.com/{argument}", alias: "gh", opensWith: true),
                .init(name: "Docs", link: "https://docs.example", alias: nil, opensWith: false),
            ])
        typealias Key = RaycastExport.Key
        XCTAssertEqual(
            export.shortcuts,
            [
                "window.left": Key(key: UInt32(kVK_LeftArrow), modifiers: UInt32(controlKey | optionKey)),
                "window.firstTwoThirds": Key(key: UInt32(kVK_ANSI_E), modifiers: UInt32(controlKey | optionKey)),
                "/Applications/Editor.app": Key(key: UInt32(kVK_ANSI_8), modifiers: UInt32(shiftKey | cmdKey)),
                "clipboard.history": Key(key: UInt32(kVK_ANSI_C), modifiers: UInt32(optionKey | cmdKey)),
                "palette.open": Key(key: UInt32(kVK_Space), modifiers: UInt32(optionKey)),
            ])
        XCTAssertTrue(export.expandsSnippets)
        XCTAssertEqual(export.inputSource, "com.apple.keylayout.ABC")
        XCTAssertEqual(export.historyExclusions, ["/Applications/Secret.app"])

        let plain = try RayconfigFile(try file(#"{"schemaVersion":3}"#, try gzip(#"{"quicklinks":{"quicklinks":1}}"#)))
        XCTAssertFalse(plain.encrypted)
        XCTAssertEqual(try plain.open(password: ""), RaycastExport())
        for size in [11, 40] { XCTAssertThrowsError(try RayconfigFile(data.prefix(size)), "\(size)") }
        XCTAssertThrowsError(try RayconfigFile(data.dropLast(box.ciphertext.count + 8)).open(password: "secret pass"))
        XCTAssertThrowsError(try RayconfigFile(Data("RAYCFG3\n".utf8) + Data(repeating: 0xFF, count: 40)))
        XCTAssertThrowsError(try RayconfigFile(Data(repeating: 1, count: 64)))
    }
}
