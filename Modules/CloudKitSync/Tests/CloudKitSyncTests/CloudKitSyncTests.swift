import CloudKit
import Testing
@testable import CloudKitSync

struct CloudKitSyncTests {

	@Test func effectiveFetchChangesErrorPropagatesZoneErrorWhenOperationSucceeds() {
		let zoneError = CKError(.changeTokenExpired)
		let effective = CloudKitZoneResult.effectiveFetchChangesError(operationResult: .success(()), zoneError: zoneError)
		#expect((effective as? CKError)?.code == .changeTokenExpired)
	}

	@Test func effectiveFetchChangesErrorUnwrapsZoneErrorFromPartialFailure() {
		let zoneID = CKRecordZone.ID(zoneName: "Articles", ownerName: CKCurrentUserDefaultName)
		let zoneError = CKError(.changeTokenExpired)
		let partialError = CKError(.partialFailure, userInfo: [CKPartialErrorsByItemIDKey: [zoneID: zoneError]])

		let effective = CloudKitZoneResult.effectiveFetchChangesError(operationResult: .failure(partialError), zoneError: zoneError)
		#expect((effective as? CKError)?.code == .changeTokenExpired)
	}

	@Test func effectiveFetchChangesErrorPreservesOperationLevelError() {
		let opError = CKError(.notAuthenticated)
		let zoneError = CKError(.operationCancelled)

		let effective = CloudKitZoneResult.effectiveFetchChangesError(operationResult: .failure(opError), zoneError: zoneError)
		#expect((effective as? CKError)?.code == .notAuthenticated)
	}

	@Test func effectiveFetchChangesErrorIsNilWhenBothSucceed() {
		let effective = CloudKitZoneResult.effectiveFetchChangesError(operationResult: .success(()), zoneError: nil)
		#expect(effective == nil)
	}

	@Test func partialFailureResolvesLimitExceededAndRetryableErrors() {
		let id1 = CKRecord.ID(recordName: "r1")
		let id2 = CKRecord.ID(recordName: "r2")

		let limitError = CKError(.partialFailure, userInfo: [
			CKPartialErrorsByItemIDKey: [id1: CKError(.limitExceeded)]
		])
		if case .limitExceeded = CloudKitZoneResult.resolve(limitError) {
			// expected
		} else {
			Issue.record("Expected .limitExceeded")
		}

		let rateLimited = CKError(.requestRateLimited, userInfo: [CKErrorRetryAfterKey: NSNumber(value: 7.5)])
		let retryPartial = CKError(.partialFailure, userInfo: [
			CKPartialErrorsByItemIDKey: [
				id1: CKError(.serverRecordChanged),
				id2: rateLimited
			]
		])
		if case .retry(let afterSeconds) = CloudKitZoneResult.resolve(retryPartial) {
			#expect(afterSeconds == 7.5)
		} else {
			Issue.record("Expected .retry(afterSeconds: 7.5)")
		}
	}

	@Test func saveIfNewPartialFailureIsBenignOnlyWhenEveryItemIsServerRecordChanged() {
		let id1 = CKRecord.ID(recordName: "r1")
		let id2 = CKRecord.ID(recordName: "r2")

		let empty: [AnyHashable: CKError] = [:]
		let allServerRecordChanged: [AnyHashable: CKError] = [
			id1: CKError(.serverRecordChanged),
			id2: CKError(.serverRecordChanged)
		]
		let mixedWithNetworkFailure: [AnyHashable: CKError] = [
			id1: CKError(.serverRecordChanged),
			id2: CKError(.networkFailure)
		]
		let internalErrorOnly: [AnyHashable: CKError] = [
			id1: CKError(.internalError)
		]

		#expect(!CloudKitZoneResult.isBenignSaveIfNewPartialFailure(empty))
		#expect(CloudKitZoneResult.isBenignSaveIfNewPartialFailure(allServerRecordChanged))
		#expect(!CloudKitZoneResult.isBenignSaveIfNewPartialFailure(mixedWithNetworkFailure))
		#expect(!CloudKitZoneResult.isBenignSaveIfNewPartialFailure(internalErrorOnly))
	}

	@Test func containsNetworkFailureDetectsDirectAndPartialNetworkFailures() {
		let id1 = CKRecord.ID(recordName: "r1")
		let id2 = CKRecord.ID(recordName: "r2")

		#expect(CloudKitZoneResult.containsNetworkFailure(CKError(.networkFailure)))
		#expect(!CloudKitZoneResult.containsNetworkFailure(CKError(.serverRecordChanged)))

		let partialWithNetworkFailure = CKError(.partialFailure, userInfo: [
			CKPartialErrorsByItemIDKey: [
				id1: CKError(.serverRecordChanged),
				id2: CKError(.networkFailure)
			]
		])
		#expect(CloudKitZoneResult.containsNetworkFailure(partialWithNetworkFailure))

		let partialWithoutNetworkFailure = CKError(.partialFailure, userInfo: [
			CKPartialErrorsByItemIDKey: [id1: CKError(.serverRecordChanged)]
		])
		#expect(!CloudKitZoneResult.containsNetworkFailure(partialWithoutNetworkFailure))
	}
}
