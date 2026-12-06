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

	@Test func pruneBloatedReconciliationQueueReplacesRunawayV2BacklogWithRecentReadAndStarred() async throws {
		let account = accountManager.createAccount(type: .onMyMac)
		defer {
			accountManager.deleteAccount(account)
		}

		let suiteName = "CloudKitReconciliationTest-\(UUID().uuidString)"
		let defaults = try #require(UserDefaults(suiteName: suiteName))
		defer {
			defaults.removePersistentDomain(forName: suiteName)
		}

		let feedURL = "https://example.com/reconcile-feed.xml"
		let feed = account.createFeed(with: "Example", url: feedURL, feedID: feedURL, homePageURL: nil)
		account.addFeedToTreeAtTopLevel(feed)

		let now = Date()
		let recentItem = ParsedItem(syncServiceID: nil, uniqueID: "recent-read", feedURL: feedURL, url: "https://example.com/recent", externalURL: nil, title: "Recent", language: nil, contentHTML: nil, contentText: nil, markdown: nil, summary: nil, imageURL: nil, thumbnailURL: nil, bannerImageURL: nil, datePublished: now, dateModified: nil, authors: nil, tags: nil, attachments: nil)
		let oldItem = ParsedItem(syncServiceID: nil, uniqueID: "old-read", feedURL: feedURL, url: "https://example.com/old", externalURL: nil, title: "Old", language: nil, contentHTML: nil, contentText: nil, markdown: nil, summary: nil, imageURL: nil, thumbnailURL: nil, bannerImageURL: nil, datePublished: now.addingTimeInterval(-30 * 24 * 60 * 60), dateModified: nil, authors: nil, tags: nil, attachments: nil)
		_ = await account.updateAsync(feedID: feedURL, parsedItems: [recentItem, oldItem], deleteOlder: false)

		let articles = await account.fetchArticlesAsync(.feed(feed))
		let recentArticle = try #require(articles.first { $0.uniqueID == "recent-read" })
		let oldArticle = try #require(articles.first { $0.uniqueID == "old-read" })
		_ = await account.updateStatusesAsync(articleIDs: [recentArticle.articleID, oldArticle.articleID], statusKey: .read, flag: true)

		let syncDatabasePath = (account.dataFolder as NSString).appendingPathComponent("Sync.sqlite3")
		let syncDatabase = SyncDatabase(databasePath: syncDatabasePath)

		var bloatedStatuses = Set<SyncStatus>()
		for index in 0..<600 {
			bloatedStatuses.insert(SyncStatus(articleID: "historical-\(index)", key: .read, flag: true))
		}
		await syncDatabase.insertStatuses(bloatedStatuses)
		defaults.set(true, forKey: CloudKitAccountDelegate.queuedReconciliationStatusesV2Key(for: account.accountID))

		await CloudKitAccountDelegate.pruneBloatedReconciliationQueueOnce(for: account, syncDatabase: syncDatabase, userDefaults: defaults, threshold: 500)

		let pendingReadIDs = try await syncDatabase.selectPendingReadStatusArticleIDs()
		#expect(pendingReadIDs == [recentArticle.articleID])
		#expect(try await syncDatabase.selectPendingCount() == 1)
		#expect(defaults.bool(forKey: CloudKitAccountDelegate.cleanedReconciliationQueueKey(for: account.accountID)))
		#expect(defaults.bool(forKey: CloudKitAccountDelegate.queuedRecentReconciliationStatusesKey(for: account.accountID)))
	}
}
