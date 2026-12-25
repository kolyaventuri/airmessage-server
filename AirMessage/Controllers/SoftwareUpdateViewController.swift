//
// Created by Cole Feuer on 2021-10-03.
//

import Foundation
import AppKit
import WebKit
import Ink

class SoftwareUpdateViewController: NSViewController {
	//Outlets
	@IBOutlet weak var descriptionLabel: NSTextField!
	@IBOutlet weak var webViewContainer: NSView!
	
	//Parameters
	public var updateData: UpdateStruct!
	
	override func viewWillAppear() {
		super.viewWillAppear()
		
		//Create the WebView
		let configuration = WKWebViewConfiguration()
		configuration.defaultWebpagePreferences.allowsContentJavaScript = false
		let webView = WKWebView(frame: .zero, configuration: configuration)
		webView.frame = webViewContainer.bounds
		webView.navigationDelegate = self
		webView.wantsLayer = true
		webView.layer!.borderWidth = 1
		webView.layer!.borderColor = NSColor.lightGray.cgColor
		webViewContainer.addSubview(webView)
		webViewContainer.autoresizesSubviews = true
		
		//Load the update notes
		let parser = MarkdownParser()
		let notesHTML = """
						<meta name="color-scheme" content="dark light">
						<meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'">
						<span style="font-family: sans-serif; font-size: \(NSFont.systemFontSize)">
						\(parser.html(from: updateData.notes))
						</span>
						"""
		webView.loadHTMLString(notesHTML, baseURL: nil)
		
		//Set the update description
		descriptionLabel.stringValue = String(format: NSLocalizedString("message.update.available", comment: ""), updateData.versionName, Bundle.main.infoDictionary!["CFBundleShortVersionString"] as! String)
	}
	
	override func viewDidAppear() {
		super.viewDidAppear()
		
		//Set the window title
		view.window!.title = NSLocalizedString("label.software_update", comment: "")
		
		//Focus app
		NSApp.activate(ignoringOtherApps: true)
	}
	
	@IBAction func onRemindLater(_ sender: Any) {
		//Close window
		view.window!.close()
	}
	
	@IBAction func onInstallUpdate(_ sender: Any) {
		// The fork has no signed installation channel. Only open a user-approved HTTPS link.
		NSWorkspace.shared.open(updateData.downloadURL)
		view.window?.close()
	}
}

extension SoftwareUpdateViewController: WKNavigationDelegate {
	//Open clicked links in the browser
	func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
		if navigationAction.navigationType == .linkActivated, let url = UpdateHelper.httpsURL(navigationAction.request.url?.absoluteString) {
			NSWorkspace.shared.open(url)
			decisionHandler(.cancel)
		} else if navigationAction.request.url?.absoluteString != "about:blank" {
			decisionHandler(.cancel)
		} else {
			decisionHandler(.allow)
		}
	}
}
