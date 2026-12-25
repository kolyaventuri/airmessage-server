//
//  AppDelegate.swift
//  AirMessage
//
//  Created by Cole Feuer on 2021-01-03.
//

import Foundation
import AppKit

// XCTest loads this app as its host. Never start services or request access in tests.
let isTestHost = ProcessInfo.processInfo.environment["AIR_MESSAGE_TESTING"] == "1"
	|| ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
	|| NSClassFromString("XCTestCase") != nil

@main
class AppDelegate: NSObject, NSApplicationDelegate {
	//Status bar
	private var statusBarItem: NSStatusItem!
	private var menuItemPrimary: NSMenuItem!
	private var menuItemSecondary: NSMenuItem!
	private var menuItemPreferences: NSMenuItem!
	
	//UI state
	public var currentServerState = ServerState.stopped
	public var currentClientCount = 0
	public var isSetupMode = false
	
	func applicationDidFinishLaunching(_ notification: Notification) {
		CustomQueue.register()
		guard !isTestHost else { return }
		LogManager.log("Starting AirMessage Server version \(Bundle.main.infoDictionary!["CFBundleShortVersionString"] as! String)", level: .info)
		
		//Initialize preferences
		PreferencesManager.shared.registerPreferences()
		
		//Register status bar item
		statusBarItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
		
		let statusButton = statusBarItem.button!
		statusButton.image = NSImage(named: NSImage.Name("StatusBarIcon"))
		
		let statusBarMenu = NSMenu()
		statusBarMenu.autoenablesItems = false
		menuItemPrimary = statusBarMenu.addItem(withTitle: "", action: nil, keyEquivalent: "")
		menuItemPrimary.isEnabled = false
		menuItemSecondary = statusBarMenu.addItem(withTitle: "", action: nil, keyEquivalent: "")
		statusBarMenu.addItem(NSMenuItem.separator())
		menuItemPreferences = statusBarMenu.addItem(withTitle: NSLocalizedString("action.preferences", comment: ""), action: #selector(onOpenPreferences), keyEquivalent: "")
		statusBarMenu.addItem(NSMenuItem.separator())
		statusBarMenu.addItem(withTitle: NSLocalizedString("action.about_airmessage", comment: ""), action: #selector(onAboutApp), keyEquivalent: "")
		statusBarMenu.addItem(withTitle: NSLocalizedString("action.quit_airmessage", comment: ""), action: #selector(onQuitApp), keyEquivalent: "")
		statusBarItem.menu = statusBarMenu
		
		//Register notification center observers
		NotificationCenter.default.addObserver(self, selector: #selector(onUpdateServerState), name: NotificationNames.updateServerState, object: nil)
		NotificationCenter.default.addObserver(self, selector: #selector(onUpdateSetupMode), name: NotificationNames.updateSetupMode, object: nil)
		NotificationCenter.default.addObserver(self, selector: #selector(onUpdateConnectionCount), name: NotificationNames.updateConnectionCount, object: nil)
		
		if !PreferencesManager.shared.isConfigured {
			//Show welcome window
			isSetupMode = true
			OnboardingViewController.open()
			NSApp.activate(ignoringOtherApps: true)
		} else {
			ConnectionManager.shared.setProxy(DataProxyTCP(port: PreferencesManager.shared.serverPort))
			launchServer()
		}
		
		//Update the menu
		updateMenu()
		
		//Prevent system from sleeping
		lockSystemSleep()
	}
	
	func applicationWillTerminate(_ notification: Notification) {
		guard !isTestHost else { return }
		//Remove notification center observers
		NotificationCenter.default.removeObserver(self)
		
		//Allow system to sleep
		releaseSystemSleep()
		
		//Disconnect
		ConnectionManager.shared.stop()
		DatabaseManager.shared.stop()
		FaceTimeHelper.stop()
	}
	
	@objc private func onUpdateServerState(notification: NSNotification) {
		currentServerState = ServerState(rawValue: notification.userInfo![NotificationNames.updateServerStateParam] as! Int)!
		updateMenu()
	}
	
	@objc private func onUpdateSetupMode(notification: NSNotification) {
		isSetupMode = notification.userInfo![NotificationNames.updateSetupModeParam] as! Bool
		updateMenu()
	}
	
	@objc private func onUpdateConnectionCount(notification: NSNotification) {
		currentClientCount = notification.userInfo![NotificationNames.updateConnectionCountParam] as! Int
		updateMenu()
	}
	
	private func updateMenu() {
		menuItemPrimary.title = currentServerState.description
		menuItemSecondary.isEnabled = true
		
		if currentServerState.isError {
			menuItemSecondary.title = NSLocalizedString("action.retry", comment: "")
			menuItemSecondary.action = #selector(onRestartServer)
		} else {
			menuItemSecondary.action = #selector(onOpenClientList)
			menuItemSecondary.title = String(format: NSLocalizedString("message.status.connected_count", comment: ""), currentClientCount)
		}
		
		menuItemPreferences.isEnabled = !isSetupMode
	}
	
	@objc private func onOpenPreferences() {
		PreferencesViewController.open()
	}
	
	@objc private func onRestartServer() {
		launchServer()
	}
	
	@objc private func onOpenClientList() {
		ClientListViewController.open()
	}
	
	@objc private func onAboutApp() {
		NSApplication.shared.orderFrontStandardAboutPanel(self)
	}
	
	@objc private func onQuitApp() {
		NSApplication.shared.terminate(self)
	}
}
