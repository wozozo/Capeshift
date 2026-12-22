import Foundation
import ImageIO
import UniformTypeIdentifiers

struct ChromeProfile: Codable, Hashable, Sendable {
    let directory: String
    let name: String
    /// A small PNG of the Google account’s picture.
    var picture: Data?
}

enum ChromeProfiles {
    enum Problem: Error, Equatable {
        /// macOS 27 and later protect browser data until the user allows access.
        case blocked
        case missing, unreadable
    }

    private struct State: Decodable {
        struct Profiles: Decodable {
            struct Info: Decodable {
                let name: String
                let gaia_picture_file_name: String?
                let use_gaia_picture: Bool?
                let is_using_default_avatar: Bool?

                /// Follows Chrome, which prefers the account’s picture unless the user chose another one.
                var picture: String? {
                    guard use_gaia_picture == true || is_using_default_avatar == true,
                        let file = gaia_picture_file_name, !file.isEmpty
                    else { return nil }
                    return file
                }
            }
            let info_cache: [String: Info]
        }
        let profile: Profiles
    }

    private static let directory = URL.applicationSupportDirectory.appending(path: "Google/Chrome")

    /// `picture` loads a picture by its path in Chrome’s data directory.
    static func parse(_ data: Data, picture: (String) -> Data? = { _ in nil }) throws -> [ChromeProfile] {
        guard let state = try? JSONDecoder().decode(State.self, from: data) else { throw Problem.unreadable }
        return state.profile.info_cache.map { directory, info in
            ChromeProfile(
                directory: directory, name: info.name, picture: info.picture.flatMap { picture("\(directory)/\($0)") })
        }
        .sorted { $0.directory.localizedStandardCompare($1.directory) == .orderedAscending }
    }

    static func read() throws -> [ChromeProfile] {
        let data: Data
        do {
            data = try Data(contentsOf: directory.appending(path: "Local State"))
        } catch CocoaError.fileReadNoPermission {
            throw Problem.blocked
        } catch CocoaError.fileReadNoSuchFile {
            throw Problem.missing
        } catch {
            throw Problem.unreadable
        }
        return try parse(data) { thumbnail(directory.appending(path: $0)) }
    }

    private static func thumbnail(_ file: URL) -> Data? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 96,
        ]
        let result = NSMutableData()
        guard let source = CGImageSourceCreateWithURL(file as CFURL, nil),
            let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
            let output = CGImageDestinationCreateWithData(result, UTType.png.identifier as CFString, 1, nil)
        else { return nil }
        CGImageDestinationAddImage(output, image, nil)
        return CGImageDestinationFinalize(output) ? result as Data : nil
    }
}
