//
//  CloudKitArticlesZoneDelegateTests.swift
//  AccountTests
//

import CloudKit
import RSParser
import Articles
import SyncDatabase
import Testing
@testable import Account

@MainActor struct CloudKitArticlesZoneDelegateTests {

	private let accountManager = TestAccountManager()
	private let zoneID = CKRecordZone.ID(zoneName: "Articles", ownerName: CKCurrentUserDefaultName)
	private let feedURL = "https://example.com/podcast.xml"
	private let audioURL = "https://example.com/episode.mp3"

	@Test func aRecordWithoutAttachmentsKeepsTheArticlesAttachments() async throws {
		let account = accountManager.createAccount(type: .onMyMac)
		defer {
			accountManager.deleteAccount(account)
		}
		let feed = account.createFeed(with: nil, url: feedURL, feedID: feedURL, homePageURL: nil)
		_ = await account.updateAsync(feedID: feedURL, parsedItems: [episode(attachments: [audioAttachment()])], deleteOlder: false)
		let article = try #require(await account.fetchArticlesAsync(.feed(feed)).first)
		#expect(article.attachments?.first?.url == audioURL)

		// Records saved before attachments were synced don’t have them.
		let record = articleRecord(articleID: article.articleID)
		try await makeDelegate(account: account).cloudKitDidModify(changed: [record], deleted: [])

		let updatedArticle = try #require(await account.fetchArticlesAsync(.feed(feed)).first)
		#expect(updatedArticle.title == "Episode from iCloud")
		#expect(updatedArticle.attachments?.first?.url == audioURL)
		#expect(updatedArticle.attachments?.first?.displayMedium == .audio)
	}

	@Test func aRecordWithAttachmentsGivesANewArticleItsAttachments() async throws {
		let account = accountManager.createAccount(type: .onMyMac)
		defer {
			accountManager.deleteAccount(account)
		}
		let feed = account.createFeed(with: nil, url: feedURL, feedID: feedURL, homePageURL: nil)
		let attachment = try #require(Attachment(url: audioURL, mimeType: "audio/mpeg", title: nil, sizeInBytes: 6552566, durationInSeconds: 522, width: nil, height: nil, medium: .audio))

		let record = articleRecord(articleID: "new-article")
		CloudKitArticlesZone.setAttachments([attachment], on: record)
		try await makeDelegate(account: account).cloudKitDidModify(changed: [record], deleted: [])

		let article = try #require(await account.fetchArticlesAsync(.feed(feed)).first)
		#expect(article.attachments == [attachment])
	}

	@Test func attachmentsRoundTripThroughARecord() throws {
		let attachment = try #require(Attachment(url: audioURL, mimeType: "audio/mpeg", title: "Episode", sizeInBytes: 6552566, durationInSeconds: 522, width: nil, height: nil, medium: .audio))
		let record = articleRecord(articleID: "article")

		#expect(CloudKitArticlesZone.attachments(of: record) == nil)
		CloudKitArticlesZone.setAttachments([attachment], on: record)
		#expect(CloudKitArticlesZone.attachments(of: record) == [attachment])
	}

	@Test func noAttachmentsLeavesTheFieldOut() {
		let record = articleRecord(articleID: "article")
		CloudKitArticlesZone.setAttachments([], on: record)
		CloudKitArticlesZone.setAttachments(nil, on: record)
		#expect(record[CloudKitArticlesZone.CloudKitArticle.Fields.attachments] == nil)
	}

	// MARK: - Helpers

	private func makeDelegate(account: Account) -> CloudKitArticlesZoneDelegate {
		let databasePath = (account.dataFolder as NSString).appendingPathComponent("Sync.sqlite3")
		return CloudKitArticlesZoneDelegate(account: account, database: SyncDatabase(databasePath: databasePath), articlesZone: nil, syncErrorHandler: nil)
	}

	private func audioAttachment() -> ParsedAttachment? {
		ParsedAttachment(url: audioURL, mimeType: "audio/mpeg", title: nil, sizeInBytes: 6552566, durationInSeconds: 522, width: nil, height: nil, medium: nil)
	}

	private func episode(attachments: [ParsedAttachment?]) -> ParsedItem {
		ParsedItem(syncServiceID: nil, uniqueID: "episode", feedURL: feedURL, url: "https://example.com/episode", externalURL: nil, title: "Episode", language: nil, contentHTML: "<p>Show notes</p>", contentText: nil, markdown: nil, summary: nil, imageURL: nil, thumbnailURL: nil, bannerImageURL: nil, datePublished: Date(timeIntervalSince1970: 1_795_000_000), dateModified: nil, authors: nil, tags: nil, attachments: attachments.compactMap { $0 })
	}

	/// An article record as another device saves it, for the episode in `episode(attachments:)`.
	private func articleRecord(articleID: String) -> CKRecord {
		let record = CKRecord(recordType: CloudKitArticlesZone.CloudKitArticle.recordType, recordID: CKRecord.ID(recordName: "a|\(articleID)", zoneID: zoneID))
		record[CloudKitArticlesZone.CloudKitArticle.Fields.feedURL] = feedURL
		record[CloudKitArticlesZone.CloudKitArticle.Fields.uniqueID] = "episode"
		record[CloudKitArticlesZone.CloudKitArticle.Fields.title] = "Episode from iCloud"
		record[CloudKitArticlesZone.CloudKitArticle.Fields.contentHTML] = "<p>Show notes</p>"
		record[CloudKitArticlesZone.CloudKitArticle.Fields.url] = "https://example.com/episode"
		record[CloudKitArticlesZone.CloudKitArticle.Fields.datePublished] = Date(timeIntervalSince1970: 1_795_000_000)
		return record
	}
}
