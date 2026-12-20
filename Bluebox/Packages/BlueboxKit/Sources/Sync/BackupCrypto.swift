import CommonCrypto
import CryptoKit
import Domain
import Foundation
import Security

/// Passphrase-based authenticated encryption for backup secrets.
///
/// `CryptoKit` does not provide PBKDF2, so the 256-bit key is derived with
/// `CommonCrypto`'s `CCKeyDerivationPBKDF` (`kCCPBKDF2`, `kCCPRFHmacAlgSHA256`,
/// 200,000 iterations, random 16-byte salt) and sealed with `CryptoKit` AES-256-GCM
/// using a random 12-byte nonce.
public enum BackupCrypto {
    public static let minimumPassphraseLength = 8
    public static let pbkdf2Iterations: UInt32 = 200_000
    public static let saltLength = 16
    public static let nonceLength = 12
    public static let keyLength = 32
    public static let tagLength = 16

    /// Derives a 256-bit `SymmetricKey` from `passphrase` and `salt` using PBKDF2-HMAC-SHA256.
    public static func deriveKey(
        passphrase: String,
        salt: Data,
        iterations: UInt32 = pbkdf2Iterations
    ) throws -> SymmetricKey {
        guard !salt.isEmpty, iterations > 0 else {
            throw BackupCryptoError.invalidBox
        }
        let passwordBytes = passphrase.utf8.map { Int8(bitPattern: $0) }
        let saltBytes = Array(salt)
        var derived = [UInt8](repeating: 0, count: keyLength)

        let status: Int32 = saltBytes.withUnsafeBufferPointer { saltBuffer in
            passwordBytes.withUnsafeBufferPointer { passBuffer in
                CCKeyDerivationPBKDF(
                    CCPBKDFAlgorithm(kCCPBKDF2),
                    passBuffer.baseAddress,
                    passwordBytes.count,
                    saltBuffer.baseAddress,
                    saltBytes.count,
                    CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256),
                    iterations,
                    &derived,
                    keyLength
                )
            }
        }

        guard status == kCCSuccess else {
            throw BackupCryptoError.keyDerivationFailed(status)
        }
        return SymmetricKey(data: derived)
    }

    /// Encrypts `secrets` into an `EncryptedSecretsBox` after enforcing the minimum passphrase length.
    public static func encrypt(
        _ secrets: BackupSecretsPayload,
        passphrase: String,
        iterations: UInt32 = pbkdf2Iterations
    ) throws -> EncryptedSecretsBox {
        guard passphrase.count >= minimumPassphraseLength else {
            throw BackupCryptoError.passphraseTooShort(minimum: minimumPassphraseLength)
        }

        let salt = try randomBytes(count: saltLength)
        let nonceData = try randomBytes(count: nonceLength)
        let nonce: AES.GCM.Nonce
        do {
            nonce = try AES.GCM.Nonce(data: nonceData)
        } catch {
            throw BackupCryptoError.encryptionFailed
        }

        let key = try deriveKey(passphrase: passphrase, salt: salt, iterations: iterations)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let plaintext = try encoder.encode(secrets)

        let sealed: AES.GCM.SealedBox
        do {
            sealed = try AES.GCM.seal(plaintext, using: key, nonce: nonce)
        } catch {
            throw BackupCryptoError.encryptionFailed
        }

        return EncryptedSecretsBox(
            algorithm: EncryptedSecretsBox.standardAlgorithm,
            iterations: Int(iterations),
            salt: salt,
            nonce: nonceData,
            ciphertext: Data(sealed.ciphertext),
            tag: Data(sealed.tag)
        )
    }

    /// Decrypts `box` using `passphrase`. Throws `.decryptionFailed` on a wrong passphrase or tampered bytes.
    public static func decrypt(
        _ box: EncryptedSecretsBox,
        passphrase: String
    ) throws -> BackupSecretsPayload {
        guard box.algorithm == EncryptedSecretsBox.standardAlgorithm,
              box.iterations > 0,
              box.iterations <= 5_000_000,
              box.salt.count == saltLength,
              box.nonce.count == nonceLength,
              box.tag.count == tagLength else {
            throw BackupCryptoError.invalidBox
        }

        let key = try deriveKey(passphrase: passphrase, salt: box.salt, iterations: UInt32(box.iterations))
        let sealedBox: AES.GCM.SealedBox
        do {
            let nonce = try AES.GCM.Nonce(data: box.nonce)
            sealedBox = try AES.GCM.SealedBox(nonce: nonce, ciphertext: box.ciphertext, tag: box.tag)
        } catch {
            throw BackupCryptoError.invalidBox
        }

        let plaintext: Data
        do {
            plaintext = try AES.GCM.open(sealedBox, using: key)
        } catch {
            throw BackupCryptoError.decryptionFailed
        }

        do {
            return try JSONDecoder().decode(BackupSecretsPayload.self, from: plaintext)
        } catch {
            throw BackupCryptoError.decryptionFailed
        }
    }

    /// Generates cryptographically secure random bytes via `SecRandomCopyBytes`.
    public static func randomBytes(count: Int) throws -> Data {
        var bytes = [UInt8](repeating: 0, count: count)
        let status = SecRandomCopyBytes(kSecRandomDefault, count, &bytes)
        guard status == errSecSuccess else {
            throw BackupCryptoError.randomGenerationFailed(status)
        }
        return Data(bytes)
    }
}

public enum BackupCryptoError: LocalizedError, Equatable, Sendable {
    case passphraseTooShort(minimum: Int)
    case keyDerivationFailed(Int32)
    case randomGenerationFailed(OSStatus)
    case encryptionFailed
    case decryptionFailed
    case invalidBox

    public var errorDescription: String? {
        switch self {
        case .passphraseTooShort(let min):
            return "Choose a passphrase of at least \(min) characters."
        case .keyDerivationFailed:
            return "Bluebox couldn't derive an encryption key on this device."
        case .randomGenerationFailed:
            return "Bluebox couldn't generate secure random bytes."
        case .encryptionFailed:
            return "Bluebox couldn't encrypt your secrets."
        case .decryptionFailed:
            return "Wrong passphrase or damaged backup."
        case .invalidBox:
            return "The encrypted secrets block in this backup is not valid."
        }
    }
}
