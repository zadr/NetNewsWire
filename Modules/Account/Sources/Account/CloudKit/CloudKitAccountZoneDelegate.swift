//
//  CloudKitAccountZoneDelegate.swift
//  Account
//
//  Created by Maurice Parker on 3/29/20.
//  Copyright © 2020 Ranchero Software, LLC. All rights reserved.
//

import Foundation
import os
import RSWeb
import CloudKit
import RSCore
import Articles
import CloudKitSync

final class CloudKitAcountZoneDelegate: CloudKitZoneDelegate {

	private typealias UnclaimedFeed = (url: URL, name: String?, editedName: String?, homePageURL: String?, feedExternalID: String)
	private var newUnclaimedFeeds = [String: [UnclaimedFeed]]()
	private var existingUnclaimedFeeds = [String: [Feed]]()
	private var knownAccountContainerExternalIDs = Set<String>()

	weak var account: Account?
	weak var articlesZone: CloudKitArticlesZone?

	/// Number of records changed in the most recent sync.
	private(set) var lastChangedCount = 0
	/// Number of records deleted in the most recent sync.
	private(set) var lastDeletedCount = 0

	/// Running totals across all pages of the current account zone fetch.
	private(set) var accumulatedChangedCount = 0
	private(set) var accumulatedDeletedCount = 0

	@MainActor init(account: Account, articlesZone: CloudKitArticlesZone?) {
		self.account = account
		self.articlesZone = articlesZone
		let savedIDs = UserDefaults.standard.stringArray(forKey: Self.accountContainerIDsKey(for: account.accountID)) ?? []
		self.knownAccountContainerExternalIDs = Set(savedIDs)
		if let externalID = account.externalID {
			self.knownAccountContainerExternalIDs.insert(externalID)
		}
	}

	func resetAccumulation() {
		accumulatedChangedCount = 0
		accumulatedDeletedCount = 0
	}

	@MainActor func cloudKitDidModify(changed: [CKRecord], deleted: [CloudKitRecordKey]) async throws {
		lastChangedCount = changed.count
		lastDeletedCount = deleted.count
		accumulatedChangedCount += changed.count
		accumulatedDeletedCount += deleted.count
		for deletedRecordKey in deleted {
			switch deletedRecordKey.recordType {
			case CloudKitAccountZone.CloudKitFeed.recordType:
				removeFeed(deletedRecordKey.recordID.externalID)
			case CloudKitAccountZone.CloudKitContainer.recordType:
				removeContainer(deletedRecordKey.recordID.externalID)
			default:
				assertionFailure("Unknown record type: \(deletedRecordKey.recordType)")
			}
		}

		for changedRecord in changed {
			switch changedRecord.recordType {
			case CloudKitAccountZone.CloudKitFeed.recordType:
				addOrUpdateFeed(changedRecord)
			case CloudKitAccountZone.CloudKitContainer.recordType:
				addOrUpdateContainer(changedRecord)
			default:
				assertionFailure("Unknown record type: \(changedRecord.recordType)")
			}
		}
	}

	@MainActor func addOrUpdateFeed(_ record: CKRecord) {
		guard let account = account,
			let urlString = record[CloudKitAccountZone.CloudKitFeed.Fields.url] as? String,
			let containerExternalIDs = record[CloudKitAccountZone.CloudKitFeed.Fields.containerExternalIDs] as? [String],
			let url = URL(string: urlString) else {
				return
		}

		let name = record[CloudKitAccountZone.CloudKitFeed.Fields.name] as? String
		let editedName = record[CloudKitAccountZone.CloudKitFeed.Fields.editedName] as? String
		let homePageURL = record[CloudKitAccountZone.CloudKitFeed.Fields.homePageURL] as? String

		if let feed = account.existingFeed(withExternalID: record.externalID) {
			updateFeed(feed, name: name, editedName: editedName, homePageURL: homePageURL, containerExternalIDs: containerExternalIDs)
		} else {
			for containerExternalID in containerExternalIDs {
				if let container = existingContainer(for: containerExternalID) {
					createFeedIfNecessary(url: url, name: name, editedName: editedName, homePageURL: homePageURL, feedExternalID: record.externalID, container: container)
				} else {
					addNewUnclaimedFeed(url: url, name: name, editedName: editedName, homePageURL: homePageURL, feedExternalID: record.externalID, containerExternalID: containerExternalID)
				}
			}
		}
	}

	@MainActor func removeFeed(_ externalID: String) {
		if let feed = account?.existingFeed(withExternalID: externalID), let containers = account?.existingContainers(withFeed: feed) {
			for container in containers {
				feed.dropConditionalGetInfo()
				container.removeFeedFromTreeAtTopLevel(feed)
			}
		}
	}

	@MainActor func addOrUpdateContainer(_ record: CKRecord) {
		guard let account = account,
			let name = record[CloudKitAccountZone.CloudKitContainer.Fields.name] as? String,
			let isAccount = record[CloudKitAccountZone.CloudKitContainer.Fields.isAccount] as? String else {
				return
		}

		if isAccount == "1" {
			addAccountRecord(record.externalID)
			return
		}

		var folder = account.existingFolder(withExternalID: record.externalID)
		folder?.name = name

		if folder == nil {
			folder = account.ensureFolder(with: name)
			folder?.externalID = record.externalID
		}

		guard let container = folder, let containerExternalID = container.externalID else { return }

		if let newUnclaimedFeeds = newUnclaimedFeeds[containerExternalID] {
			for newUnclaimedFeed in newUnclaimedFeeds {
				createFeedIfNecessary(url: newUnclaimedFeed.url,
										 name: newUnclaimedFeed.name,
										 editedName: newUnclaimedFeed.editedName,
										 homePageURL: newUnclaimedFeed.homePageURL,
										 feedExternalID: newUnclaimedFeed.feedExternalID,
										 container: container)
			}

			self.newUnclaimedFeeds.removeValue(forKey: containerExternalID)
		}

		if let existingUnclaimedFeeds = existingUnclaimedFeeds[containerExternalID] {
			for existingUnclaimedFeed in existingUnclaimedFeeds {
				// Clear the top-level safety-net fallback (no-op if not there) so we don't leave a duplicate.
				account.removeFeedFromTreeAtTopLevel(existingUnclaimedFeed)
				container.addFeedToTreeAtTopLevel(existingUnclaimedFeed)
			}
			self.existingUnclaimedFeeds.removeValue(forKey: containerExternalID)
		}
	}

	@MainActor func removeContainer(_ externalID: String) {
		if let folder = account?.existingFolder(withExternalID: externalID) {
			account?.removeFolderFromTree(folder)
		}
	}

}

private extension CloudKitAcountZoneDelegate {

	static func accountContainerIDsKey(for accountID: String) -> String {
		"\(accountID)-cloudKitAccountContainerExternalIDs"
	}

	@MainActor func existingContainer(for containerExternalID: String) -> Container? {
		guard let account else { return nil }
		if containerExternalID == account.externalID || knownAccountContainerExternalIDs.contains(containerExternalID) {
			return account
		}
		return account.existingFolder(withExternalID: containerExternalID)
	}

	@MainActor func normalizeContainerExternalID(_ containerExternalID: String) -> String {
		guard let account, let accountExternalID = account.externalID else {
			return containerExternalID
		}
		if knownAccountContainerExternalIDs.contains(containerExternalID) {
			return accountExternalID
		}
		return containerExternalID
	}

	/// Top-level feeds name the account’s iCloud record as their container. Fetched before a new
	/// account knows that record, they wait for it like feeds wait for a folder, so place them now.
	/// Remember every account container ID seen so feeds created under a duplicate account container
	/// from another device still resolve to the top-level account on subsequent incremental fetches.
	@MainActor func addAccountRecord(_ externalID: String) {
		guard let account else { return }

		if account.externalID == nil {
			account.externalID = externalID
		}
		if knownAccountContainerExternalIDs.insert(externalID).inserted {
			UserDefaults.standard.set(Array(knownAccountContainerExternalIDs).sorted(), forKey: Self.accountContainerIDsKey(for: account.accountID))
		}

		if let newUnclaimedFeeds = newUnclaimedFeeds.removeValue(forKey: externalID) {
			for newUnclaimedFeed in newUnclaimedFeeds {
				createFeedIfNecessary(url: newUnclaimedFeed.url,
										 name: newUnclaimedFeed.name,
										 editedName: newUnclaimedFeed.editedName,
										 homePageURL: newUnclaimedFeed.homePageURL,
										 feedExternalID: newUnclaimedFeed.feedExternalID,
										 container: account)
			}
		}

		if let existingUnclaimedFeeds = existingUnclaimedFeeds.removeValue(forKey: externalID) {
			for existingUnclaimedFeed in existingUnclaimedFeeds {
				account.addFeedToTreeAtTopLevel(existingUnclaimedFeed)
			}
		}
	}

	@MainActor func updateFeed(_ feed: Feed, name: String?, editedName: String?, homePageURL: String?, containerExternalIDs: [String]) {
		guard let account = account else { return }

		feed.name = name
		feed.editedName = editedName
		feed.homePageURL = homePageURL

		let existingContainers = account.existingContainers(withFeed: feed)
		let existingContainerExternalIds = existingContainers.compactMap { $0.externalID }
		let normalizedTargetContainerIDs = Array(NSOrderedSet(array: containerExternalIDs.map { normalizeContainerExternalID($0) })) as? [String] ?? containerExternalIDs

		let diff = normalizedTargetContainerIDs.difference(from: existingContainerExternalIds)

		for change in diff {
			switch change {
			case .remove(_, let externalID, _):
				if let container = existingContainers.first(where: { $0.externalID == externalID }) {
					container.removeFeedFromTreeAtTopLevel(feed)
				}
			case .insert(_, let externalID, _):
				if let container = existingContainer(for: externalID) {
					container.addFeedToTreeAtTopLevel(feed)
				} else {
					addExistingUnclaimedFeed(feed, containerExternalID: externalID)
				}
			}
		}

		// Never leave a moved feed invisible: if its destination container(s) aren't known locally yet,
		// keep it visible at the top level. addOrUpdateContainer relocates it when the folder record arrives.
		// <https://github.com/Ranchero-Software/NetNewsWire/issues/5124>
		if account.existingContainers(withFeed: feed).isEmpty {
			account.addFeedToTreeAtTopLevel(feed)
		}
	}

	@MainActor func createFeedIfNecessary(url: URL, name: String?, editedName: String?, homePageURL: String?, feedExternalID: String, container: Container) {
		guard let account = account else { return  }

		if let existingFeed = account.existingFeed(withExternalID: feedExternalID) {
			container.addFeedToTreeAtTopLevel(existingFeed)
			return
		}

		let feed = account.createFeed(with: name, url: url.absoluteString, feedID: url.absoluteString, homePageURL: homePageURL)
		feed.editedName = editedName
		feed.externalID = feedExternalID
		container.addFeedToTreeAtTopLevel(feed)
	}

	func addNewUnclaimedFeed(url: URL, name: String?, editedName: String?, homePageURL: String?, feedExternalID: String, containerExternalID: String) {
		if var unclaimedFeeds = self.newUnclaimedFeeds[containerExternalID] {
			unclaimedFeeds.append(UnclaimedFeed(url: url, name: name, editedName: editedName, homePageURL: homePageURL, feedExternalID: feedExternalID))
			self.newUnclaimedFeeds[containerExternalID] = unclaimedFeeds
		} else {
			var unclaimedFeeds = [UnclaimedFeed]()
			unclaimedFeeds.append(UnclaimedFeed(url: url, name: name, editedName: editedName, homePageURL: homePageURL, feedExternalID: feedExternalID))
			self.newUnclaimedFeeds[containerExternalID] = unclaimedFeeds
		}
	}

	func addExistingUnclaimedFeed(_ feed: Feed, containerExternalID: String) {
		if var unclaimedFeeds = self.existingUnclaimedFeeds[containerExternalID] {
			unclaimedFeeds.append(feed)
			self.existingUnclaimedFeeds[containerExternalID] = unclaimedFeeds
		} else {
			var unclaimedFeeds = [Feed]()
			unclaimedFeeds.append(feed)
			self.existingUnclaimedFeeds[containerExternalID] = unclaimedFeeds
		}
	}

}
