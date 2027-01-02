import CryptoKit
import Foundation
import WebSnapshotCrypto
import XCTest
@testable import WebSnapshot

@MainActor
func makeBiometricRegistration(_ configuration: CryptoConfiguration) throws -> BiometricConfiguration {
    let publicKey = P256.KeyAgreement.PrivateKey().publicKey
    let registration: [String: Any] = [
        "formatVersion": 1,
        "cryptoLibraryID": configuration.cryptoLibraryID.uuidString,
        "keyID": configuration.keyEncryption.keyID.uuidString,
        "revision": configuration.revision,
        "privateKeyRepresentation": Data([1, 2, 3]).base64EncodedString(),
        "encapsulatedKey": publicKey.x963Representation.base64EncodedString(),
        "encryptedPasswordKey": Data(repeating: 1, count: 48).base64EncodedString()
    ]

    return try BiometricConfigurationService.decode(JSONSerialization.data(withJSONObject: registration))
}

@MainActor
final class BiometricConfigurationFileServiceTests: XCTestCase {

    func testRegistrationRoundTripAndReplacement() throws {
        let root = try temporaryDirectory()
        defer { try? FileIO.moveToTrash(root) }

        let store = BiometricConfigurationFileService(directory: root.appendingPathComponent("Biometrics"))
        let configuration = try CryptoConfigurationService.create(password: "password")
        let id = configuration.cryptoLibraryID
        let original = try makeBiometricRegistration(configuration)

        XCTAssertNil(try store.load(id))
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.directory.path))
        try store.save(original, for: configuration)
        XCTAssertEqual(try store.load(id), original)

        let other = try CryptoConfigurationService.create(password: "other")
        XCTAssertThrowsError(try store.save(original, for: other))
        XCTAssertEqual(try store.load(id), original)
        XCTAssertNil(try store.load(other.cryptoLibraryID))

        let replacement = try makeBiometricRegistration(configuration)
        try store.save(replacement, for: configuration)
        XCTAssertEqual(try store.load(id), replacement)

        try store.remove(id)
        XCTAssertNil(try store.load(id))
        try store.remove(id)
    }

    func testCurrentRegistrationCanExceedLegacySizeLimit() throws {
        let root = try temporaryDirectory()
        defer { try? FileIO.moveToTrash(root) }
        let store = BiometricConfigurationFileService(directory: root)
        let configuration = try CryptoConfigurationService.create(password: "password")
        let registration: [String: Any] = [
            "formatVersion": 2,
            "cryptoLibraryID": configuration.cryptoLibraryID.uuidString,
            "keyID": configuration.keyEncryption.keyID.uuidString,
            "revision": configuration.revision,
            "algorithm": BiometricConfiguration.Algorithm.mlkem1024HKDFSHA512AES256GCM.rawValue,
            "privateKeyRepresentation": Data(repeating: 1, count: 10 * 1024).base64EncodedString(),
            "recipientPublicKey": Data(repeating: 2, count: 1568).base64EncodedString(),
            "encapsulatedKey": Data(repeating: 3, count: 1568).base64EncodedString(),
            "encryptedPasswordKey": Data(repeating: 4, count: 60).base64EncodedString()
        ]

        let biometric = try BiometricConfigurationService.decode(JSONSerialization.data(withJSONObject: registration))
        XCTAssertGreaterThan(try BiometricConfigurationService.encode(biometric).count, 16 * 1024)
        try store.save(biometric, for: configuration)
        XCTAssertEqual(try store.load(configuration.cryptoLibraryID), biometric)
    }

    func testRejectsDamagedOversizedAndMisplacedRegistrations() throws {
        let root = try temporaryDirectory()
        defer { try? FileIO.moveToTrash(root) }

        let store = BiometricConfigurationFileService(directory: root)
        let configuration = try CryptoConfigurationService.create(password: "password")
        let biometric = try makeBiometricRegistration(configuration)
        let misplaced = try BiometricConfigurationService.encode(biometric)

        for bytes in [Data(), Data("invalid".utf8), Data(repeating: 1, count: 16385), misplaced] {
            let id = UUID()
            let url = root.appendingPathComponent(id.uuidString + ".json")
            try bytes.write(to: url, options: .withoutOverwriting)
            XCTAssertThrowsError(try store.load(id))
            XCTAssertEqual(try Data(contentsOf: url), bytes)
        }
    }

    func testRejectsSymbolicLinksAndCloudPaths() throws {
        let root = try temporaryDirectory()
        defer { try? FileIO.moveToTrash(root) }

        let configuration = try CryptoConfigurationService.create(password: "password")
        let biometric = try makeBiometricRegistration(configuration)
        let id = configuration.cryptoLibraryID
        let store = BiometricConfigurationFileService(directory: root.appendingPathComponent("Biometrics"))
        let target = root.appendingPathComponent("Target")
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: false)
        try FileManager.default.createSymbolicLink(at: store.directory, withDestinationURL: target)

        XCTAssertThrowsError(try store.save(biometric, for: configuration))
        XCTAssertThrowsError(try store.reset())
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: target.path).isEmpty)

        let file = target.appendingPathComponent("Original")
        let bytes = try BiometricConfigurationService.encode(biometric)
        try bytes.write(to: file, options: .withoutOverwriting)
        let link = target.appendingPathComponent(id.uuidString + ".json")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: file)
        let linked = BiometricConfigurationFileService(directory: target)
        XCTAssertThrowsError(try linked.load(id))
        XCTAssertThrowsError(try linked.save(biometric, for: configuration))
        XCTAssertThrowsError(try linked.remove(id))
        XCTAssertEqual(try Data(contentsOf: file), bytes)

        let cloud = BiometricConfigurationFileService(directory: root.appendingPathComponent("Library/CloudStorage/Biometrics"))
        XCTAssertThrowsError(try cloud.save(biometric, for: configuration))
        XCTAssertFalse(FileManager.default.fileExists(atPath: cloud.directory.path))
    }

    private func temporaryDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }
}
