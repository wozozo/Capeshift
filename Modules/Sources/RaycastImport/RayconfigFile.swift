import CommandAPI
import CommonCrypto
import CryptoKit
import Foundation

/// A settings export from Raycast 2. The format isn’t documented; this follows what Raycast 2.17 writes.
public struct RayconfigFile: Sendable {
    private struct Header: Decodable {
        struct Encryption: Decodable { let iv, salt: String }
        let encryption: Encryption?
    }

    private static let magic = Data("RAYCFG3\n".utf8)
    private static let tagLength = 16
    private static let damaged = Failure.message("This Raycast export is damaged or incomplete.")

    private let payload: Data
    private let encryption: (iv: Data, salt: Data)?
    public var encrypted: Bool { encryption != nil }

    /// Reads the header only, so a wrong file is refused before a password is asked for.
    public init(_ data: Data) throws {
        let data = Data(data)
        guard data.starts(with: Self.magic) else {
            throw Failure.message("This file isn’t a Raycast 2 export. Export your settings again with Raycast 2.")
        }
        let start = Self.magic.count + 4
        guard data.count > start else { throw Self.damaged }
        let length = data[Self.magic.count..<start].reversed().reduce(0) { $0 << 8 | Int($1) }
        guard (1...1_048_576).contains(length), data.count > start + length else { throw Self.damaged }
        let header: Header
        do {
            header = try JSONDecoder().decode(Header.self, from: Self.gunzip(data[start..<start + length]))
        } catch { throw Self.damaged }
        payload = Data(data[(start + length)...])
        encryption = try header.encryption.map {
            guard let iv = Data(hex: $0.iv), iv.count >= 12, let salt = Data(hex: $0.salt) else { throw Self.damaged }
            return (iv, salt)
        }
    }

    /// Decrypts and reads the settings. Slow, so call it off the main thread.
    public func open(password: String) throws -> RaycastExport {
        var content = payload
        if let encryption {
            guard payload.count > Self.tagLength else { throw Self.damaged }
            let key = try scrypt(Data(password.utf8), salt: encryption.salt, n: 16_384, r: 8, p: 1, length: 32)
            do {
                let box = try AES.GCM.SealedBox(
                    nonce: AES.GCM.Nonce(data: encryption.iv), ciphertext: payload.dropLast(Self.tagLength),
                    tag: payload.suffix(Self.tagLength))
                content = try AES.GCM.open(box, using: SymmetricKey(data: key))
            } catch { throw Failure.message("The password is wrong, or the file is damaged.") }
        }
        do { return try JSONDecoder().decode(RaycastExport.self, from: Self.gunzip(content)) } catch {
            throw Self.damaged
        }
    }

    /// Raycast writes the shortest gzip header, with no optional fields.
    private static func gunzip(_ data: Data) throws -> Data {
        guard data.count > 18, data.starts(with: [0x1F, 0x8B, 8, 0]) else { throw damaged }
        return try (data.dropFirst(10).dropLast(8) as NSData).decompressed(using: .zlib) as Data
    }
}

private extension Data {
    init?(hex: String) {
        let digits = hex.compactMap(\.hexDigitValue)
        guard digits.count == hex.count, digits.count.isMultiple(of: 2) else { return nil }
        self.init(stride(from: 0, to: digits.count, by: 2).map { UInt8(digits[$0] << 4 | digits[$0 + 1]) })
    }
}

/// RFC 7914. Neither CryptoKit nor CommonCrypto offers scrypt.
func scrypt(_ password: Data, salt: Data, n: Int, r: Int, p: Int, length: Int) throws -> Data {
    let words = 32 * r
    let block = try pbkdf2(password, salt: salt, length: p * words * 4)
    var state = block.withUnsafeBytes { bytes in
        (0..<p * words).map { UInt32(littleEndian: bytes.loadUnaligned(fromByteOffset: $0 * 4, as: UInt32.self)) }
    }
    var table = [UInt32](repeating: 0, count: n * words)
    var scratch = [UInt32](repeating: 0, count: words)
    state.withUnsafeMutableBufferPointer { state in
        table.withUnsafeMutableBufferPointer { table in
            scratch.withUnsafeMutableBufferPointer { scratch in
                for lane in 0..<p {
                    let x = UnsafeMutableBufferPointer(rebasing: state[lane * words..<(lane + 1) * words])
                    for i in 0..<n {
                        for k in 0..<words { table[i * words + k] = x[k] }
                        mixBlocks(x, scratch, r: r)
                    }
                    for _ in 0..<n {
                        let j = Int(x[words - 16]) & (n - 1)
                        for k in 0..<words { x[k] ^= table[j * words + k] }
                        mixBlocks(x, scratch, r: r)
                    }
                }
            }
        }
    }
    let mixed = state.reduce(into: Data(capacity: state.count * 4)) { data, word in
        withUnsafeBytes(of: word.littleEndian) { data.append(contentsOf: $0) }
    }
    return try pbkdf2(password, salt: mixed, length: length)
}

private func pbkdf2(_ password: Data, salt: Data, length: Int) throws -> Data {
    var key = [UInt8](repeating: 0, count: length)
    let status = password.withUnsafeBytes { password in
        CCKeyDerivationPBKDF(
            CCPBKDFAlgorithm(kCCPBKDF2), password.bindMemory(to: CChar.self).baseAddress, password.count,
            [UInt8](salt), salt.count, CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), 1, &key, length)
    }
    guard status == kCCSuccess else { throw Failure.message("Couldn’t use this password.") }
    return Data(key)
}

/// scryptBlockMix with Salsa20/8.
private func mixBlocks(_ x: UnsafeMutableBufferPointer<UInt32>, _ output: UnsafeMutableBufferPointer<UInt32>, r: Int) {
    withUnsafeTemporaryAllocation(of: UInt32.self, capacity: 32) { buffer in
        let last = (2 * r - 1) * 16
        for k in 0..<16 { buffer[k] = x[last + k] }
        for i in 0..<2 * r {
            for k in 0..<16 {
                buffer[k] ^= x[i * 16 + k]
                buffer[16 + k] = buffer[k]
            }
            for _ in 0..<4 {
                quarter(buffer, 0, 4, 8, 12)
                quarter(buffer, 5, 9, 13, 1)
                quarter(buffer, 10, 14, 2, 6)
                quarter(buffer, 15, 3, 7, 11)
                quarter(buffer, 0, 1, 2, 3)
                quarter(buffer, 5, 6, 7, 4)
                quarter(buffer, 10, 11, 8, 9)
                quarter(buffer, 15, 12, 13, 14)
            }
            // Even blocks go to the first half and odd blocks to the second.
            let target = (i / 2 + (i & 1) * r) * 16
            for k in 0..<16 {
                buffer[k] &+= buffer[16 + k]
                output[target + k] = buffer[k]
            }
        }
        for k in 0..<32 * r { x[k] = output[k] }
    }
}

@inline(__always)
private func quarter(_ x: UnsafeMutableBufferPointer<UInt32>, _ a: Int, _ b: Int, _ c: Int, _ d: Int) {
    @inline(__always) func rotated(_ value: UInt32, _ count: UInt32) -> UInt32 { value << count | value >> (32 - count) }
    x[b] ^= rotated(x[a] &+ x[d], 7)
    x[c] ^= rotated(x[b] &+ x[a], 9)
    x[d] ^= rotated(x[c] &+ x[b], 13)
    x[a] ^= rotated(x[d] &+ x[c], 18)
}
