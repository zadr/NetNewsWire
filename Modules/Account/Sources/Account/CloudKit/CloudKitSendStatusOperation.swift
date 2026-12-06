//
//  CloudKitSendStatusOperation.swift
//  Account
//
//  Created by Maurice Parker on 5/2/20.
//  Copyright © 2020 Ranchero Software, LLC. All rights reserved.
//

import Foundation
import Articles
import os
import RSCore
import RSWeb
import SyncDatabase
import CloudKitSync
import ActivityLog

final class CloudKitSendStatusOperation: MainThreadOperation, @unchecked Sendable {
	private let blockSize = 150
	private weak var account: Account?
	private weak var articlesZone: CloudKitArticlesZone?
	private let accountID: String
	private var syncDatabase: SyncDatabase
	private let syncArticleContentForUnreadArticles: @Sendable () -> Bool
	private static let logger = cloudKitLogger
	let syncErrorHandler: CloudKitSyncErrorHandler?

	/// Number of statuses successfully sent during this run. Read after the
	/// operation completes.
	private(set) var sentCount = 0

	/// Whether any statuses failed to send. Read after the operation completes.
	private(set) var didFail = false

	/// Error encountered while sending statuses, if any. Read after the operation completes.
	private(set) var error: Error?

	init(account: Account, articlesZone: CloudKitArticlesZone, database: SyncDatabase, syncArticleContentForUnreadArticles: @escaping @Sendable () -> Bool, syncErrorHandler: CloudKitSyncErrorHandler?) {
		self.account = account
		self.accountID = account.accountID
		self.articlesZone = articlesZone
		self.syncDatabase = database
		self.syncArticleContentForUnreadArticles = syncArticleContentForUnreadArticles
		self.syncErrorHandler = syncErrorHandler
		super.init(name: "CloudKitSendStatusOperation")
	}

	@MainActor override func run() {
		Self.logger.debug("iCloud: Sending article statuses")

		let activityLog = ActivityLog.shared
		let taskNumber = activityLog.nextTaskNumberString()
		let activityID = activityLog.createActivity(owner: .account(accountID: accountID, displayName: account?.nameForDisplay ?? accountID), kind: .sendArticleStatuses, detail: "Sending article statuses \(taskNumber)")
		activityLog.didStart(id: activityID)

		Task { @MainActor in
			do {
				let result = try await selectForProcessing()
				self.sentCount = result.sent
				Self.logger.debug("iCloud: Finished sending article statuses")
				if isCanceled {
					activityLog.didFail(id: activityID, error: CloudKitAccountDelegateError.unknown)
				} else if result.sent == 0 {
					activityLog.didComplete(id: activityID, message: "No statuses to send", durationIsSignificant: false)
				} else {
					var message = "\(result.sent) status\(result.sent == 1 ? "" : "es") sent"
					if result.withContent > 0 {
						message += " (\(result.withContent) with content)"
					}
					activityLog.didComplete(id: activityID, message: message)
				}
			} catch {
				self.didFail = true
				self.error = error
				Self.logger.debug("iCloud: Send status error: \(error.localizedDescription)")
				activityLog.didFail(id: activityID, error: error)
			}
			didComplete()
		}
	}
}

@MainActor private extension CloudKitSendStatusOperation {

	typealias SendResult = (sent: Int, withContent: Int)

	/// Returns the total number of statuses sent and the subset whose article content was also uploaded.
	func selectForProcessing() async throws -> SendResult {
		guard !isCanceled else {
			return (0, 0)
		}

		// A failed read is an error, not an empty queue — reporting it as “No statuses to send”
		// hid statuses that never went out.
		let syncStatuses = try await syncDatabase.selectForProcessing(limit: blockSize)
		guard !syncStatuses.isEmpty else {
			return (0, 0)
		}

		guard let batch = try await processStatuses(Array(syncStatuses)) else {
			return (0, 0)
		}

		let rest = try await selectForProcessing()
		return (batch.sent + rest.sent, batch.withContent + rest.withContent)
	}

	/// Returns the batch's send counts, or nil if processing should stop (account/zone gone).
	func processStatuses(_ syncStatuses: [SyncStatus]) async throws -> SendResult? {
		guard let account, let articlesZone else {
			return nil
		}

		let articleIDs = Set(syncStatuses.map({ $0.articleID }))
		let articles = await account.fetchArticlesAsync(.articleIDs(articleIDs))

		let syncStatusesDict = Dictionary(grouping: syncStatuses, by: { $0.articleID })
		let articlesDict = articles.reduce(into: [String: Article]()) { result, article in
			result[article.articleID] = article
		}
		let statusUpdates = syncStatusesDict.compactMap { (key, value) in
			CloudKitArticleStatusUpdate(articleID: key, statuses: value, article: articlesDict[key], syncArticleContentForUnreadArticles: self.syncArticleContentForUnreadArticles)
		}

		// Drop orphaned sync rows (such as `.new` for articles no longer in the local DB)
		// so they don't stay stuck at the front of syncStatus or abort subsequent batches.
		let validArticleIDs = Set(statusUpdates.map({ $0.articleID }))
		let orphanedArticleIDs = articleIDs.subtracting(validArticleIDs)
		if !orphanedArticleIDs.isEmpty {
			await syncDatabase.deleteSelectedForProcessing(orphanedArticleIDs)
		}

		if statusUpdates.isEmpty {
			return (0, 0)
		}

		do {
			let withContent = try await account.logActivity(
				kind: .sendArticleStatuses,
				detail: ActivityLog.shared.nextTaskNumberString(),
				successMessage: { "\(statusUpdates.count) status\(statusUpdates.count == 1 ? "" : "es") sent\($0 > 0 ? " (\($0) with content)" : "")" },
				{
					try await articlesZone.modifyArticles(statusUpdates)
				}
			)
			await syncDatabase.deleteSelectedForProcessing(validArticleIDs)
			return (statusUpdates.count, withContent)
		} catch {
			await syncDatabase.resetSelectedForProcessing(validArticleIDs)
			syncErrorHandler?(error, "Sending article status", #fileID, #function, #line)
			Self.logger.error("iCloud: Send article status modify articles error: \(error.localizedDescription)")
			throw error
		}
	}

}
