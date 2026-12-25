//
// Created by Cole Feuer on 2021-11-13.
//

import Foundation

protocol DataProxy: AnyObject {
	/**
	 Sets the delegate of this proxy for updates
	 */
	var delegate: DataProxyDelegate? { get set }
	
	/**
	 Gets a list of connected clients
	 */
	var connections: [ClientConnection] { get }
	var connectionsLock: ReadWriteLock { get }
	
	/**
	 Starts this server, allowing it to accept incoming connections
	 */
	func startServer()
	
	/**
	 Stops the server, disconnecting all connected clients
	 */
	func stopServer()
	
	/**
	 Sends a message to the specified client
	 - Parameters:
	   - data: The data to send
	   - client: The client to send the data to, or nil to broadcast
	   - encrypt: Whether or not to encrypt this data
	   - onSent: A callback invoked when the message is sent, or nil to ignore
	 */
	func send(message data: Data, to client: ClientConnection?, encrypt: Bool, onSent: (() -> Void)?)
	
	/**
	 Disconnects a client from this server
	 */
	func disconnect(client: ClientConnection)
}
