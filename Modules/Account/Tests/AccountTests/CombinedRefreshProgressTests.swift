//
//  CombinedRefreshProgressTests.swift
//  AccountTests
//

import Foundation
import RSCore
import Testing
@testable import Account

@MainActor struct CombinedRefreshProgressTests {

	@Test func overlappingStartStopKeepsProgressActiveUntilFinalStop() {
		var currentProgress = [ProgressInfo(numberOfTasks: 5, numberCompleted: 1, numberRemaining: 4)]
		let combined = CombinedRefreshProgress(activeProgressInfosProvider: { currentProgress })

		combined.start()
		#expect(!combined.isComplete)
		#expect(combined.progressInfo == ProgressInfo(numberOfTasks: 5, numberCompleted: 1, numberRemaining: 4))

		// An overlapping refreshAll() call starts and returns immediately when accounts are busy.
		combined.start()
		combined.stop()

		// Progress must remain active for the first refresh.
		#expect(!combined.isComplete)
		#expect(combined.progressInfo == ProgressInfo(numberOfTasks: 5, numberCompleted: 1, numberRemaining: 4))

		currentProgress = [ProgressInfo()]
		combined.stop()
		#expect(combined.isComplete)
		#expect(combined.progressInfo == ProgressInfo())
	}
}
