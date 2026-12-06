//
//  CombinedRefreshProgress.swift
//  NetNewsWire
//
//  Created by Brent Simmons on 10/7/17.
//  Copyright © 2017 Ranchero Software, LLC. All rights reserved.
//

import Foundation
import RSCore
import RSWeb

/// Combine the refresh progress of multiple accounts into one place,
/// for use by refresh status view and so on.
@MainActor public final class CombinedRefreshProgress: ProgressInfoReporter {
	public static let shared = CombinedRefreshProgress()

	public var progressInfo = ProgressInfo() {
		didSet {
			if progressInfo != oldValue {
				postProgressInfoDidChangeNotification()
			}
		}
	}

	public var isComplete: Bool {
		!isStarted || progressInfo.numberRemaining < 1
	}

	private let activeProgressInfosProvider: @MainActor () -> [ProgressInfo]

	private var activeStartCount = 0
	private var isStarted: Bool {
		activeStartCount > 0
	}

	init(activeProgressInfosProvider: @escaping @MainActor () -> [ProgressInfo] = { AccountManager.shared.activeAccounts.map { $0.progressInfo } }) {
		self.activeProgressInfosProvider = activeProgressInfosProvider
		NotificationCenter.default.addObserver(self, selector: #selector(progressInfoDidChange(_:)), name: .progressInfoDidChange, object: nil)
	}

	func start() {
		activeStartCount += 1
		if activeStartCount == 1 {
			progressInfo = ProgressInfo()
			updateProgressInfoFromActiveAccounts()
		}
	}

	func stop() {
		guard activeStartCount > 0 else {
			return
		}
		activeStartCount -= 1
		if activeStartCount == 0 {
			progressInfo = ProgressInfo()
		}
	}

	@objc func progressInfoDidChange(_ notification: Notification) {
		guard isStarted else {
			return
		}
		guard notification.object is Account else {
			return
		}

		updateProgressInfoFromActiveAccounts()
	}
}

private extension CombinedRefreshProgress {
	func updateProgressInfoFromActiveAccounts() {
		let currentProgressInfo = progressInfo

		let progressInfos = activeProgressInfosProvider()
		let updatedProgressInfo = ProgressInfo.combined(progressInfos)
		var updatedNumberOfTasks = updatedProgressInfo.numberOfTasks
		var updatedNumberCompleted = updatedProgressInfo.numberCompleted
		var updatedNumberRemaining = updatedProgressInfo.numberRemaining

		if updatedNumberOfTasks < currentProgressInfo.numberOfTasks {
			updatedNumberOfTasks = currentProgressInfo.numberOfTasks
		}
		if updatedNumberCompleted < currentProgressInfo.numberCompleted {
			updatedNumberCompleted = currentProgressInfo.numberCompleted
		}
		if updatedNumberCompleted > updatedProgressInfo.numberOfTasks {
			updatedNumberOfTasks = updatedNumberCompleted
		}
		updatedNumberRemaining = updatedNumberOfTasks - updatedNumberCompleted

		progressInfo = ProgressInfo(numberOfTasks: updatedNumberOfTasks,
									numberCompleted: updatedNumberCompleted,
									numberRemaining: updatedNumberRemaining)
	}

	func reset() {
		progressInfo = ProgressInfo()
	}
}
