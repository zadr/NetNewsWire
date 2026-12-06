//
//  CloudKitResult.swift
//  RSCore
//
//  Created by Maurice Parker on 3/26/20.
//  Copyright © 2020 Ranchero Software, LLC. All rights reserved.
//

import Foundation
import CloudKit

public enum CloudKitZoneResult {
	case success
	case retry(afterSeconds: Double)
	case limitExceeded
	case changeTokenExpired
	case partialFailure(errors: [AnyHashable: CKError])
	case serverRecordChanged
	case zoneNotFound
	case userDeletedZone
	case failure(error: Error)

	public static func resolve(_ error: Error?) -> CloudKitZoneResult {
        guard error != nil else { return .success }

		cloudKitLogger.info("CloudKitZoneResult: resolve found error \(error.debugDescription)")

		guard let ckError = error as? CKError else {
            return .failure(error: error!)
        }

		switch ckError.code {
		case .serviceUnavailable, .requestRateLimited, .zoneBusy:
			if let retry = ckError.userInfo[CKErrorRetryAfterKey] as? NSNumber {
				return .retry(afterSeconds: retry.doubleValue)
			} else {
				return .failure(error: CloudKitError(ckError))
			}
		case .zoneNotFound:
			return .zoneNotFound
		case .userDeletedZone:
			return .userDeletedZone
		case .changeTokenExpired:
			return .changeTokenExpired
		case .serverRecordChanged:
			return .serverRecordChanged
		case .partialFailure:
			if let partialErrors = ckError.userInfo[CKPartialErrorsByItemIDKey] as? [AnyHashable: CKError] {
				if let zoneResult = anyRequestErrors(partialErrors) {
					return zoneResult
				} else {
					return .partialFailure(errors: partialErrors)
				}
			} else {
				return .failure(error: CloudKitError(ckError))
			}
		case .limitExceeded:
			return .limitExceeded
		default:
			return .failure(error: CloudKitError(ckError))
		}
	}
	public static func isBenignSaveIfNewPartialFailure(_ errors: [AnyHashable: CKError]) -> Bool {
		!errors.isEmpty && errors.values.allSatisfy { $0.code == .serverRecordChanged }
	}

	public static func containsNetworkFailure(_ error: Error) -> Bool {
		guard let ckError = error as? CKError else {
			return false
		}
		if ckError.code == .networkFailure {
			return true
		}
		if ckError.code == .partialFailure,
		   let partialErrors = ckError.userInfo[CKPartialErrorsByItemIDKey] as? [AnyHashable: CKError] {
			return partialErrors.values.contains { $0.code == .networkFailure }
		}
		return false
	}

	/// Combines the operation-level result of `CKFetchRecordZoneChangesOperation` with any per-zone
	/// error reported by `recordZoneFetchResultBlock`. Per-zone errors (such as `.changeTokenExpired`)
	/// can arrive while the operation-level block reports `.success(())` or `.partialFailure`.
	public static func effectiveFetchChangesError(operationResult: Result<Void, Error>, zoneError: Error?) -> Error? {
		switch operationResult {
		case .success:
			return zoneError
		case .failure(let operationError):
			if let ckError = operationError as? CKError, ckError.code == .partialFailure, let zoneError {
				return zoneError
			}
			return operationError
		}
	}
}

private extension CloudKitZoneResult {

	static func anyRequestErrors(_ errors: [AnyHashable: CKError]) -> CloudKitZoneResult? {
		if errors.values.contains(where: { $0.code == .changeTokenExpired }) {
			return .changeTokenExpired
		}
		if errors.values.contains(where: { $0.code == .zoneNotFound }) {
			return .zoneNotFound
		}
		if errors.values.contains(where: { $0.code == .userDeletedZone }) {
			return .userDeletedZone
		}
		// An unavailable account inside a partial failure is the real story —
		// don’t report it as “some items failed, but the operation succeeded overall.”
		if let accountError = errors.values.first(where: { $0.code == .accountTemporarilyUnavailable || $0.code == .notAuthenticated }) {
			return .failure(error: CloudKitError(accountError))
		}
		if errors.values.contains(where: { $0.code == .limitExceeded }) {
			return .limitExceeded
		}
		let retryableErrors = errors.values.filter {
			$0.code == .serviceUnavailable || $0.code == .requestRateLimited || $0.code == .zoneBusy
		}
		if !retryableErrors.isEmpty {
			let retryAfter = retryableErrors.compactMap { ($0.userInfo[CKErrorRetryAfterKey] as? NSNumber)?.doubleValue }.max()
			if let retryAfter {
				return .retry(afterSeconds: retryAfter)
			}
			return .failure(error: CloudKitError(retryableErrors[0]))
		}
		return nil
	}
}
