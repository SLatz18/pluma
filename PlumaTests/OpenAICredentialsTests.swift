import Foundation
import XCTest
@testable import Pluma

@MainActor
final class OpenAICredentialsTests: XCTestCase {
    func testHostStartsWithoutAccessToTheInstalledAppsKey() throws {
        guard PlumaApp.isRunningTests else { throw XCTSkip("Requires a hosted test") }
        let credentials = OpenAICredentials.forCurrentProcess()
        XCTAssertFalse(credentials.hasKey)
        XCTAssertEqual(credentials.state, .missing)
        #if DEBUG
        // The live Reader catalog uses the direct provider, bypassing the UI fixture.
        XCTAssertFalse(OpenAIKey.isPresent)
        XCTAssertNil(OpenAIKey.current)
        #endif
    }

    func testSuccessfulStatusNeedsAnActualModelList() {
        for bad in ["<html>Log in</html>", "{}", #"{"data":[{}]}"#] {
            guard case .unavailable = OpenAICredentialValidator.classify(statusCode: 200, data: Data(bad.utf8)) else {
                return XCTFail("Accepted a response that was not a model list")
            }
        }
        XCTAssertEqual(OpenAICredentialValidator.classify(
            statusCode: 200, data: Data(#"{"data":[{"id":"fixture"}]}"#.utf8)
        ), .valid)
    }

    func testClearingAnInferredCustomDestinationDoesNotEnableDefaultRequests() {
        let suite = "Pluma.GatewayTests.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        Preferences.setCloudBaseURLString("https://example.invalid/v1", to: defaults)
        let credentials = OpenAICredentials(
            initialHasKey: false, defaults: defaults, hasStoredKey: { false },
            keyProvider: { nil }, saveKey: { _ in }, clearKey: {}, validator: { _ in .valid }
        )
        XCTAssertTrue(credentials.useCustomEndpoint)
        credentials.endpointBaseURLString = ""
        XCTAssertFalse(credentials.isEndpointEntryValid)
        XCTAssertThrowsError(try OpenAIEndpoint.url("responses", from: defaults))
        XCTAssertThrowsError(try OpenAIEndpoint.websocketURL("realtime", from: defaults))
    }

    func testSaveTrimsKeyPublishesReadyAndBumpsRevision() async {
        let store = CredentialMemoryStore()
        let credentials = makeCredentials(store: store, validation: .valid)

        await credentials.save("  sk-test-value\n")

        XCTAssertEqual(store.key, "sk-test-value")
        XCTAssertTrue(credentials.hasKey)
        XCTAssertEqual(credentials.state, .ready)
        XCTAssertEqual(credentials.revision, 1)
    }

    func testInvalidAndOfflineValidationRemainDistinct() async {
        let invalidStore = CredentialMemoryStore(key: "sk-invalid")
        let invalid = makeCredentials(
            store: invalidStore,
            validation: .invalid("Rejected by OpenAI")
        )
        await invalid.validate()
        XCTAssertEqual(invalid.state, .invalid("Rejected by OpenAI"))
        XCTAssertTrue(invalid.hasKey, "Validation must not silently delete a rejected key")

        let offlineStore = CredentialMemoryStore(key: "sk-offline")
        let offline = makeCredentials(
            store: offlineStore,
            validation: .offline("No network")
        )
        await offline.validate()
        XCTAssertEqual(offline.state, .offline("No network"))
        XCTAssertTrue(offline.hasKey, "Being offline must not be presented as an invalid key")
    }

    func testEndpointChangeInvalidatesValidationVerdict() async {
        let store = CredentialMemoryStore(key: "sk-ready")
        let credentials = makeCredentials(store: store, validation: .valid)
        await credentials.validate()
        XCTAssertEqual(credentials.state, .ready)

        // A verdict describes one destination; pointing elsewhere makes it stale.
        credentials.endpointBaseURLString = "https://other.example/openai/v1"
        XCTAssertEqual(credentials.state, .stored)

        await credentials.validate()
        XCTAssertEqual(credentials.state, .ready)

        credentials.useCustomEndpoint.toggle()
        XCTAssertEqual(credentials.state, .stored)
    }

    func testInvalidCustomEndpointCannotValidateAnExistingKey() async {
        let credentials = makeCredentials(store: CredentialMemoryStore(key: "test"), validation: .valid)
        XCTAssertEqual(credentials.cloudTitle, "OpenAI")
        credentials.useCustomEndpoint = true
        XCTAssertEqual(credentials.cloudTitle, "Custom endpoint")
        XCTAssertFalse(credentials.isEndpointEntryValid)
        await credentials.validate()
        XCTAssertNotEqual(credentials.state, .ready)
        credentials.endpointBaseURLString = "https://example.com/v1"
        await credentials.validate()
        XCTAssertEqual(credentials.state, .ready)
    }

    func testSaveFailureIsPublishedWithoutClaimingSuccess() async {
        let store = CredentialMemoryStore(saveError: CredentialFixtureError.saveDenied)
        let credentials = makeCredentials(store: store, validation: .valid)

        await credentials.save("sk-cannot-save")

        XCTAssertFalse(credentials.hasKey)
        XCTAssertEqual(
            credentials.state,
            .keychainFailure(CredentialFixtureError.saveDenied.localizedDescription)
        )
        XCTAssertEqual(credentials.revision, 0)
    }

    func testDeleteFailurePreservesPresenceAndPublishesError() {
        let store = CredentialMemoryStore(
            key: "sk-existing",
            clearError: CredentialFixtureError.deleteDenied
        )
        let credentials = makeCredentials(store: store, validation: .valid)

        credentials.remove()

        XCTAssertTrue(credentials.hasKey)
        XCTAssertEqual(
            credentials.state,
            .keychainFailure(CredentialFixtureError.deleteDenied.localizedDescription)
        )
        XCTAssertEqual(credentials.revision, 0)
    }

    func testValidationHTTPAndNetworkClassification() {
        XCTAssertEqual(OpenAICredentialValidator.classify(statusCode: 200), .valid)
        XCTAssertEqual(
            OpenAICredentialValidator.classify(statusCode: 401),
            .invalid("The endpoint rejected this key. Check the key and its project access.")
        )

        let offline = OpenAICredentialValidator.classify(
            error: URLError(.notConnectedToInternet)
        )
        guard case .offline = offline else {
            return XCTFail("A network outage must remain distinct from an invalid credential")
        }

        let service = OpenAICredentialValidator.classify(statusCode: 503)
        guard case .unavailable = service else {
            return XCTFail("A service outage must not be presented as an invalid credential")
        }
    }

    /// Isolated defaults are load-bearing: the test host is the app itself, so
    /// `.standard` here is the user's real preference domain — a credentials
    /// object writing endpoint settings through it would edit live settings.
    private func makeCredentials(
        store: CredentialMemoryStore,
        validation: OpenAICredentialValidation,
        function: String = #function
    ) -> OpenAICredentials {
        let suite = "OpenAICredentialsTests.\(function)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        return OpenAICredentials(
            initialHasKey: store.hasKey,
            defaults: defaults,
            hasStoredKey: { store.hasKey },
            keyProvider: { store.key },
            saveKey: { try store.save($0) },
            clearKey: { try store.clear() },
            validator: { _ in validation }
        )
    }
}

private final class CredentialMemoryStore: @unchecked Sendable {
    private let lock = NSLock()
    private var storedKey: String?
    private let saveError: (any Error)?
    private let clearError: (any Error)?

    init(
        key: String? = nil,
        saveError: (any Error)? = nil,
        clearError: (any Error)? = nil
    ) {
        storedKey = key
        self.saveError = saveError
        self.clearError = clearError
    }

    var key: String? {
        lock.withLock { storedKey }
    }

    var hasKey: Bool { key != nil }

    func save(_ value: String) throws {
        if let saveError { throw saveError }
        lock.withLock { storedKey = value }
    }

    func clear() throws {
        if let clearError { throw clearError }
        lock.withLock { storedKey = nil }
    }
}

private enum CredentialFixtureError: LocalizedError {
    case saveDenied
    case deleteDenied

    var errorDescription: String? {
        switch self {
        case .saveDenied: "Keychain refused the test save."
        case .deleteDenied: "Keychain refused the test delete."
        }
    }
}
