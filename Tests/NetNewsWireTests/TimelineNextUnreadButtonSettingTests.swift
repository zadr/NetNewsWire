//
//  TimelineNextUnreadButtonSettingTests.swift
//  NetNewsWireTests
//

import AppKit
import Foundation
import Testing

@testable import NetNewsWire

@Suite(.serialized)
@MainActor struct TimelineNextUnreadButtonSettingTests {

	@Test func defaultIsTrue() {
		#expect(AppDefaults.Key.timelineShowNextUnreadButton == "timelineShowNextUnreadButton")
		#expect(AppDefaults.commonRegisteredDefaults[AppDefaults.Key.timelineShowNextUnreadButton] as? Bool == true)

		withRestoredDefault {
			UserDefaults.standard.removeObject(forKey: AppDefaults.Key.timelineShowNextUnreadButton)
			#expect(AppDefaults.timelineShowNextUnreadButton == true)
		}
	}

	@Test func setterPersistsAndPostsNotification() {
		withRestoredDefault {
			let observer = NotificationCounter()
			NotificationCenter.default.addObserver(observer, selector: #selector(NotificationCounter.handleNotification(_:)), name: .timelineShowNextUnreadButtonDidChange, object: nil)
			defer {
				NotificationCenter.default.removeObserver(observer)
			}

			AppDefaults.timelineShowNextUnreadButton = false
			#expect(AppDefaults.timelineShowNextUnreadButton == false)
			#expect(UserDefaults.standard.bool(forKey: AppDefaults.Key.timelineShowNextUnreadButton) == false)
			#expect(observer.count == 1)

			AppDefaults.timelineShowNextUnreadButton = true
			#expect(AppDefaults.timelineShowNextUnreadButton == true)
			#expect(UserDefaults.standard.bool(forKey: AppDefaults.Key.timelineShowNextUnreadButton) == true)
			#expect(observer.count == 2)
		}
	}

	@Test func preferencesViewControllerLoadsAndWiresCheckbox() throws {
		try withRestoredDefault {
			AppDefaults.timelineShowNextUnreadButton = true

			let controller = TimelinePreferencesViewController()
			_ = controller.view
			controller.viewWillAppear()

			let checkbox = try #require(controller.timelineShowNextUnreadButton)
			#expect(checkbox.state == .on)

			checkbox.state = .off
			controller.timelineShowNextUnreadButtonDidChange(checkbox)
			#expect(AppDefaults.timelineShowNextUnreadButton == false)

			AppDefaults.timelineShowNextUnreadButton = true
			#expect(checkbox.state == .on)
		}
	}

	private func withRestoredDefault(_ body: () throws -> Void) rethrows {
		let key = AppDefaults.Key.timelineShowNextUnreadButton
		let previousValue = UserDefaults.standard.object(forKey: key)
		defer {
			if let previousValue {
				UserDefaults.standard.set(previousValue, forKey: key)
			} else {
				UserDefaults.standard.removeObject(forKey: key)
			}
		}
		try body()
	}
}

@MainActor private final class NotificationCounter: NSObject {

	var count = 0

	@objc func handleNotification(_ notification: Notification) {
		count += 1
	}
}
