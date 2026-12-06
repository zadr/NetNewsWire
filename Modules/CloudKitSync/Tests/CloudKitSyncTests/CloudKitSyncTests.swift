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

	@Test @MainActor func fetchChangesAccumulatorCallbacksRunSafelyOffMainThread() async throws {
		let zoneID = CKRecordZone.ID(zoneName: "Articles", ownerName: CKCurrentUserDefaultName)
		let op = CKFetchRecordZoneChangesOperation(recordZoneIDs: [zoneID], configurationsByRecordZoneID: nil)
		let accumulator = CloudKitFetchChangesOperationAccumulator(initialChangeToken: nil)

		let (state, result) = await withCheckedContinuation { (continuation: CheckedContinuation<(UncheckedSendableBox<FetchChangesState>, Result<Void, Error>), Never>) in
			accumulator.configure(operation: op, zoneName: zoneID.zoneName) { snapshot, result in
				continuation.resume(returning: (snapshot, result))
			}

			let opBox = UncheckedSendableBox(value: op)

			// Simulate CloudKit invoking all callbacks on a background queue.
			DispatchQueue.global(qos: .utility).async {
				let changedID = CKRecord.ID(recordName: "s|1", zoneID: zoneID)
				let record = CKRecord(recordType: "ArticleStatus", recordID: changedID)
				opBox.value.recordWasChangedBlock?(changedID, .success(record))

				let deletedID = CKRecord.ID(recordName: "s|2", zoneID: zoneID)
				opBox.value.recordWithIDWasDeletedBlock?(deletedID, "ArticleStatus")

				opBox.value.recordZoneFetchResultBlock?(zoneID, .failure(CKError(.changeTokenExpired)))
				opBox.value.fetchRecordZoneChangesResultBlock?(.success(()))
			}
		}

		#expect(state.value.changedRecords.count == 1)
		#expect(state.value.changedRecords.first?.recordID.recordName == "s|1")
		#expect(state.value.deletedRecordKeys.count == 1)
		#expect(state.value.deletedRecordKeys.first?.recordID.recordName == "s|2")
		#expect((state.value.zoneError as? CKError)?.code == .changeTokenExpired)
		let effective = CloudKitZoneResult.effectiveFetchChangesError(operationResult: result, zoneError: state.value.zoneError)
		#expect((effective as? CKError)?.code == .changeTokenExpired)
	}

	@Test @MainActor func queryAccumulatorCallbacksRunSafelyOffMainThread() async throws {
		let zoneID = CKRecordZone.ID(zoneName: "Articles", ownerName: CKCurrentUserDefaultName)
		let query = CKQuery(recordType: "ArticleStatus", predicate: NSPredicate(value: true))
		let op = CKQueryOperation(query: query)
		let accumulator = CloudKitQueryOperationAccumulator()

		let (recordsBox, result) = await withCheckedContinuation { (continuation: CheckedContinuation<(UncheckedSendableBox<[CKRecord]>, Result<CKQueryOperation.Cursor?, Error>), Never>) in
			accumulator.configure(operation: op) { snapshot, result in
				continuation.resume(returning: (snapshot, result))
			}

			let opBox = UncheckedSendableBox(value: op)

			// Simulate CloudKit invoking query callbacks on a background queue.
			DispatchQueue.global(qos: .utility).async {
				let recordID = CKRecord.ID(recordName: "s|99", zoneID: zoneID)
				let record = CKRecord(recordType: "ArticleStatus", recordID: recordID)
				opBox.value.recordMatchedBlock?(recordID, .success(record))
				opBox.value.queryResultBlock?(.success(nil))
			}
		}

		#expect(recordsBox.value.count == 1)
		#expect(recordsBox.value.first?.recordID.recordName == "s|99")
		if case .success(let cursor) = result {
			#expect(cursor == nil)
		} else {
			Issue.record("Expected .success(nil)")
		}
	}
}
