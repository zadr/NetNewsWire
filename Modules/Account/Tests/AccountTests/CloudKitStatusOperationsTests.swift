//
//  CloudKitStatusOperationsTests.swift
//  AccountTests
//

import Foundation
import RSCore
import RSParser
import SyncDatabase
import CloudKitSync
import Testing
@testable import Account

@MainActor struct CloudKitStatusOperationsTests {

	private let accountManager = TestAccountManager()

	@Test func receiveStatusOperationCapturesZoneError() async throws {
		let account = accountManager.createAccount(type: .onMyMac)
		defer {
			accountManager.deleteAccount(account)
		}

		// A zone without a database fails `fetchChangesInZone` with `CloudKitZoneError.unknown`.
		let articlesZone = CloudKitArticlesZone(container: nil, syncArticleContentForUnreadArticles: { false })
		let queue = MainThreadOperationQueue()
		let op = CloudKitReceiveStatusOperation(articlesZone: articlesZone, accountID: account.accountID, accountDisplayName: account.nameForDisplay)

		await withCheckedContinuation { continuation in
			op.completionBlock = { _ in
				continuation.resume()
			}
			queue.add(op)
		}

		#expect(op.error != nil)
	}

	@Test func sendStatusOperationCleansOrphansAndContinuesToNextBatch() async throws {
		let account = accountManager.createAccount(type: .onMyMac)
		defer {
			accountManager.deleteAccount(account)
		}

		let feedURL = "https://example.com/feed.xml"
		let feed = account.createFeed(with: "Example", url: feedURL, feedID: feedURL, homePageURL: nil)
		account.addFeedToTreeAtTopLevel(feed)
		let item = ParsedItem(syncServiceID: nil, uniqueID: "real-1", feedURL: feedURL, url: "https://example.com/1", externalURL: nil, title: "Real", language: nil, contentHTML: nil, contentText: nil, markdown: nil, summary: nil, imageURL: nil, thumbnailURL: nil, bannerImageURL: nil, datePublished: Date(), dateModified: nil, authors: nil, tags: nil, attachments: nil)
		_ = await account.updateAsync(feedID: feedURL, parsedItems: [item], deleteOlder: false)
		let realArticle = try #require(await account.fetchArticlesAsync(.feed(feed)).first)

		let syncDatabasePath = (account.dataFolder as NSString).appendingPathComponent("Sync.sqlite3")
		let syncDatabase = SyncDatabase(databasePath: syncDatabasePath)

		// Queue more than one blockSize (150) of orphaned `.new` statuses first (rowids 1..160),
		// then one real `.read` status (rowid 161) so Batch 1 is 150 pure orphans and Batch 2
		// contains the remaining 10 orphans plus the real status.
		var orphanStatuses = Set<SyncStatus>()
		for index in 0..<160 {
			orphanStatuses.insert(SyncStatus(articleID: "orphan-\(String(format: "%03d", index))", key: .new, flag: true))
		}
		await syncDatabase.insertStatuses(orphanStatuses)
		await syncDatabase.insertStatuses([SyncStatus(articleID: realArticle.articleID, key: .read, flag: true)])

		let articlesZone = CloudKitArticlesZone(container: nil, syncArticleContentForUnreadArticles: { false })
		let queue = MainThreadOperationQueue()
		let op = CloudKitSendStatusOperation(account: account, articlesZone: articlesZone, database: syncDatabase, syncArticleContentForUnreadArticles: { false }, syncErrorHandler: nil)

		await withCheckedContinuation { continuation in
			op.completionBlock = { _ in
				continuation.resume()
			}
			queue.add(op)
		}

		// All 160 orphans must be deleted across batches, and the real status must have been attempted
		// (failing against nil database, leaving only that 1 row pending).
		let remainingCount = try await syncDatabase.selectPendingCount()
		#expect(remainingCount == 1)
		#expect(op.didFail)
		#expect(op.error != nil)
	}
}
