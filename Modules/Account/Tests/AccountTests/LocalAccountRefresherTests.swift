//
//  LocalAccountRefresherTests.swift
//  AccountTests
//

import Foundation
import RSWeb
import ArticlesDatabase
import Testing
@testable import Account

@MainActor struct LocalAccountRefresherTests {

	private let accountManager = TestAccountManager()

	private final class SlowDelegate: LocalAccountRefresherDelegate {
		var didFinishHandlingChanges = false
		var receivedNewCount = 0

		func localAccountRefresher(_ refresher: LocalAccountRefresher, articleChanges: ArticleChanges) async {
			try? await Task.sleep(for: .milliseconds(100))
			receivedNewCount += articleChanges.new?.count ?? 0
			didFinishHandlingChanges = true
		}
	}

	private final class DummyDownloadDelegate: DownloadSessionDelegate {
		func downloadSession(_ downloadSession: DownloadSession, conditionalGetInfoFor: URL) -> HTTPConditionalGetInfo? { nil }
		func downloadSession(_ downloadSession: DownloadSession, didReceiveResponse url: URL) {}
		func downloadSession(_ downloadSession: DownloadSession, didSkip url: URL, reason: String) {}
		func downloadSession(_ downloadSession: DownloadSession, downloadDidComplete: URL, response: URLResponse?, data: Data, error: NSError?) {}
		func downloadSession(_ downloadSession: DownloadSession, shouldContinueAfterReceivingData: Data, url: URL) -> Bool { true }
		func downloadSession(_ downloadSession: DownloadSession, httpError statusCode: Int, url: URL) {}
		func downloadSession(_ downloadSession: DownloadSession, didFollowRedirectFor url: URL, from fromURL: URL, to toURL: URL, statusCode: Int) {}
		func downloadSessionDidComplete(_ downloadSession: DownloadSession) {}
	}

	@Test func refreshFeedsWaitsForParsingAndAsyncDelegateBeforeReturning() async throws {
		let account = accountManager.createAccount(type: .onMyMac)
		defer {
			accountManager.deleteAccount(account)
		}

		let feedURLString = "https://example.com/slow-parse-feed.xml"
		let feed = account.createFeed(with: "Example", url: feedURLString, feedID: feedURLString, homePageURL: nil)
		account.addFeedToTreeAtTopLevel(feed)

		let rssData = Data("""
		<?xml version="1.0" encoding="UTF-8"?>
		<rss version="2.0">
		  <channel>
		    <title>Example</title>
		    <link>https://example.com/</link>
		    <item>
		      <guid>item-1</guid>
		      <title>Hello</title>
		      <link>https://example.com/1</link>
		    </item>
		  </channel>
		</rss>
		""".utf8)

		let dummySession = DownloadSession(delegate: DummyDownloadDelegate())
		var capturedRefresher: LocalAccountRefresher?
		let refresher = LocalAccountRefresher { urls in
			guard let refresher = capturedRefresher, let url = urls.first else {
				return
			}
			let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!
			refresher.downloadSession(dummySession, downloadDidComplete: url, response: response, data: rssData, error: nil)
			// Downloads finish immediately while parsing and async delegate work are still running.
			refresher.downloadSessionDidComplete(dummySession)
		}
		capturedRefresher = refresher

		let delegate = SlowDelegate()
		refresher.delegate = delegate

		let completed = await refresher.refreshFeeds([feed])

		#expect(completed)
		#expect(delegate.didFinishHandlingChanges)
		#expect(delegate.receivedNewCount == 1)
	}

	@Test func canceledDownloadDuringSuspendDoesNotUpdateLastCheckDateAndMarksRefreshIncomplete() async throws {
		let account = accountManager.createAccount(type: .onMyMac)
		defer {
			accountManager.deleteAccount(account)
		}

		let feedURLString = "https://example.com/canceled-feed.xml"
		let feed = account.createFeed(with: "Canceled", url: feedURLString, feedID: feedURLString, homePageURL: nil)
		account.addFeedToTreeAtTopLevel(feed)
		#expect(feed.lastCheckDate == nil)

		let dummySession = DownloadSession(delegate: DummyDownloadDelegate())
		var capturedRefresher: LocalAccountRefresher?
		let refresher = LocalAccountRefresher { urls in
			guard let refresher = capturedRefresher, let url = urls.first else {
				return
			}
			refresher.suspend()
			let cancelError = NSError(domain: NSURLErrorDomain, code: NSURLErrorCancelled)
			refresher.downloadSession(dummySession, downloadDidComplete: url, response: nil, data: Data(), error: cancelError)
			refresher.downloadSessionDidComplete(dummySession)
		}
		capturedRefresher = refresher

		let completed = await refresher.refreshFeeds([feed])

		#expect(!completed)
		#expect(feed.lastCheckDate == nil)
	}

	@Test func canceledSingleDownloadWithoutSuspendStillCompletesRefresh() async throws {
		let account = accountManager.createAccount(type: .onMyMac)
		defer {
			accountManager.deleteAccount(account)
		}

		let feedURLString = "https://example.com/single-canceled-feed.xml"
		let feed = account.createFeed(with: "Canceled", url: feedURLString, feedID: feedURLString, homePageURL: nil)
		account.addFeedToTreeAtTopLevel(feed)

		let dummySession = DownloadSession(delegate: DummyDownloadDelegate())
		var capturedRefresher: LocalAccountRefresher?
		let refresher = LocalAccountRefresher { urls in
			guard let refresher = capturedRefresher, let url = urls.first else {
				return
			}
			let cancelError = NSError(domain: NSURLErrorDomain, code: NSURLErrorCancelled)
			refresher.downloadSession(dummySession, downloadDidComplete: url, response: nil, data: Data(), error: cancelError)
			refresher.downloadSessionDidComplete(dummySession)
		}
		capturedRefresher = refresher

		let completed = await refresher.refreshFeeds([feed])

		#expect(completed)
		#expect(feed.lastCheckDate == nil)
	}

	@Test func supersededRefreshWithInFlightParseTaskDoesNotHangNextRefresh() async throws {
		let account = accountManager.createAccount(type: .onMyMac)
		defer {
			accountManager.deleteAccount(account)
		}

		let feed1URLString = "https://example.com/superseded-feed-1.xml"
		let feed1 = account.createFeed(with: "Feed 1", url: feed1URLString, feedID: feed1URLString, homePageURL: nil)
		let feed2URLString = "https://example.com/superseded-feed-2.xml"
		let feed2 = account.createFeed(with: "Feed 2", url: feed2URLString, feedID: feed2URLString, homePageURL: nil)
		account.addFeedToTreeAtTopLevel(feed1)
		account.addFeedToTreeAtTopLevel(feed2)

		let rssData = Data("""
		<?xml version="1.0" encoding="UTF-8"?>
		<rss version="2.0">
		  <channel>
		    <title>Example</title>
		    <link>https://example.com/</link>
		    <item>
		      <guid>item-superseded</guid>
		      <title>Hello</title>
		      <link>https://example.com/1</link>
		    </item>
		  </channel>
		</rss>
		""".utf8)

		let dummySession = DownloadSession(delegate: DummyDownloadDelegate())
		var capturedRefresher: LocalAccountRefresher?
		var callCount = 0
		let refresher = LocalAccountRefresher { urls in
			guard let refresher = capturedRefresher, let url = urls.first else {
				return
			}
			callCount += 1
			let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!
			if callCount == 1 {
				// Start a slow parse task and do NOT complete downloadSession before the second refresh supersedes it.
				refresher.downloadSession(dummySession, downloadDidComplete: url, response: response, data: rssData, error: nil)
			} else {
				// Let the old parse task finish while the second refresh is waiting, then finish the second refresh.
				Task { @MainActor in
					try? await Task.sleep(for: .milliseconds(150))
					refresher.downloadSessionDidComplete(dummySession)
				}
			}
		}
		capturedRefresher = refresher
		refresher.delegate = SlowDelegate()

		let firstTask = Task { @MainActor in
			await refresher.refreshFeeds([feed1])
		}
		try? await Task.sleep(for: .milliseconds(20))
		let secondCompleted = await refresher.refreshFeeds([feed2])

		#expect(await !firstTask.value)
		#expect(secondCompleted)
	}
}
