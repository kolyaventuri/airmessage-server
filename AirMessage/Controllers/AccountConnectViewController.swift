//
//  AccountConnectViewController.swift
//  AirMessage
//
//  Created by Cole Feuer on 2021-01-04.
//

import AppKit
import AppAuth

private let oidServiceConfiguration = OIDServiceConfiguration(
	authorizationEndpoint: URL(string: "https://accounts.google.com/o/oauth2/v2/auth")!,
	  tokenEndpoint: URL(string: "https://oauth2.googleapis.com/token")!
  )

class AccountConnectViewController: NSViewController {
	@IBOutlet weak var cancelButton: NSButton!
	@IBOutlet weak var loadingProgressIndicator: NSProgressIndicator!
	@IBOutlet weak var loadingLabel: NSTextField!
	
	let redirectHandler = OIDRedirectHTTPHandler(successURL: nil)
	
	private var signInTask: Task<Void, Never>?
	private var isConnecting = false
	private var currentDataProxy: DataProxyConnect!
	private var currentUserID: String!
	private var currentEmailAddress: String!
	
	public var onAccountConfirm: ((_ userID: String, _ emailAddress: String) -> Void)?
	
	override func viewDidLoad() {
		super.viewDidLoad()
		//Prevent resizing
		preferredContentSize = view.frame.size
	}
	
	override func viewDidAppear() {
		super.viewDidAppear()
		
		guard let config = ConnectConfiguration.current else {
			showError(message: NSLocalizedString("message.register.error.sign_in", comment: ""), showReconnect: false)
			return
		}

		//Start the HTTP server
		var httpListenerError: NSError?
		let redirectURL = redirectHandler.startHTTPListener(&httpListenerError)
		if let httpListenerError = httpListenerError {
			showError(message: httpListenerError.localizedDescription, showReconnect: false)
			return
		}
		
		//Start the authorization flow
		let request = OIDAuthorizationRequest(
			configuration: oidServiceConfiguration,
			clientId: config.clientID,
			clientSecret: config.clientSecret,
			scopes: [
				"openid",
				"https://www.googleapis.com/auth/userinfo.email",
				"profile"
			],
			redirectURL: redirectURL,
			responseType: "code",
			additionalParameters: ["prompt": "select_account"]
		)
		
		redirectHandler.currentAuthorizationFlow = OIDAuthState.authState(byPresenting: request, presenting: view.window!) { [weak self] result, error in
			DispatchQueue.main.async { [weak self] in
				guard let self = self else { return }
				
				//Surface errors to the user
				if let error = error as? NSError {
					//Don't show cancellation errors
					if error.domain == OIDGeneralErrorDomain {
						if error.code == OIDErrorCode.userCanceledAuthorizationFlow.rawValue {
							//If the user cancelled, dismiss the view controller
							self.dismiss(self)
							return
						} else if error.code == OIDErrorCode.programCanceledAuthorizationFlow.rawValue {
							//If we cancelled (for example, the user closed the window), do nothing
							return
						}
					}
					self.showError(message: error.localizedDescription, showReconnect: false)

					return
				}
				
				//Start a connection with the ID token
				guard let idToken = result?.lastTokenResponse?.idToken else {
					self.showError(message: NSLocalizedString("message.register.error.sign_in", comment: ""), showReconnect: false)
					return
				}
				self.startConnection(config: config, idToken: idToken, callbackURL: redirectURL.absoluteString)
			}
		}
		
		//Update the view
		setLoading(false)
		loadingProgressIndicator.startAnimation(self)
		
		//Register for authentication and connection updates
		NotificationCenter.default.addObserver(self, selector: #selector(onUpdateServerState), name: NotificationNames.updateServerState, object: nil)
	}
	
	override func viewDidDisappear() {
		super.viewDidDisappear()
		signInTask?.cancel()
		signInTask = nil
		redirectHandler.cancelHTTPListener()
		
		//Remove update listeners
		NotificationCenter.default.removeObserver(self)
	}
	
	/**
	 Sets the view controller's views to reflect the loading state
	 */
	private func setLoading(_ loading: Bool) {
		cancelButton.isEnabled = !loading
		loadingLabel.isHidden = !loading
	}
	
	private func startConnection(config: ConnectConfiguration, idToken: String, callbackURL: String) {
		setLoading(true)
		signInTask = Task { [weak self] in
			do {
				let result = try await config.signIn(idToken: idToken, callbackURL: callbackURL)
				guard let self, !Task.isCancelled else { return }
				self.isConnecting = true
				self.currentUserID = result.localId
				self.currentEmailAddress = result.email

				let proxy = DataProxyConnect(userID: result.localId, idToken: result.idToken)
				self.currentDataProxy = proxy
				ConnectionManager.shared.setProxy(proxy)
				ConnectionManager.shared.start()
			} catch {
				guard !Task.isCancelled else { return }
				self?.showError(message: NSLocalizedString("message.register.error.sign_in", comment: ""), showReconnect: false)
			}
		}
	}

	/**
	 Shows an alert dialog that informs the user of a successful connection
	 */
	private func showSuccess() {
		let alert = NSAlert()
		alert.alertStyle = .informational
		alert.messageText = NSLocalizedString("message.register.success.title", comment: "")
		alert.informativeText = NSLocalizedString("message.register.success.description", comment: "")
		alert.beginSheetModal(for: view.window!) { response in
			self.dismiss(self)
			self.onAccountConfirm?(self.currentUserID, self.currentEmailAddress)
		}
	}
	
	/**
	 Shows an alert dialog that informs the user of an error
	 - Parameters:
	   - message: The message to display to the user
	   - showReconnect: Whether to show a retry button that restarts the server
	 */
	private func showError(message: String, showReconnect: Bool) {
		let alert = NSAlert()
		alert.alertStyle = .warning
		alert.messageText = NSLocalizedString("message.register.error.title", comment: "")
		alert.informativeText = message
		if showReconnect {
			alert.addButton(withTitle: NSLocalizedString("action.retry", comment: ""))
		}
		alert.addButton(withTitle: NSLocalizedString("action.cancel", comment: ""))
		alert.beginSheetModal(for: view.window!) { response in
			if showReconnect && response == .alertFirstButtonReturn {
				//Reconnect and try again
				self.isConnecting = true
				ConnectionManager.shared.start()
			} else {
				//Dismiss the dialog
				self.dismiss(self)
			}
		}
	}
	
	@objc private func onUpdateServerState(notification: NSNotification) {
		guard isConnecting else { return }
		
		let serverState = ServerState(rawValue: notification.userInfo![NotificationNames.updateServerStateParam] as! Int)!
		if serverState == .running {
			//Set the data proxy as registered
			self.currentDataProxy.setRegistered()
			
			//Show a success dialog and close the view
			showSuccess()
			
			isConnecting = false
		} else if serverState.isError {
			//Show an error dialog
			showError(message: serverState.description, showReconnect: serverState.recoveryType == .retry)
			
			isConnecting = false
		}
	}
}
