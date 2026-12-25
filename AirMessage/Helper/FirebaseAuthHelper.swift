//
//  FirebaseAuthHelper.swift
//  AirMessage
//
//  Created by Cole Feuer on 2021-07-18.
//

import Foundation

//https://firebase.google.com/docs/reference/rest/auth

struct ConnectConfiguration {
	static let current = ConnectConfiguration(info: Bundle.main.infoDictionary ?? [:])
	let apiKey: String
	let clientID: String
	let clientSecret: String

	init?(info: [String: Any]) {
		func setting(_ name: String) -> String? {
			guard let value = (info[name] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
				  !value.isEmpty else { return nil }
			return value
		}
		guard ConnectConstants.parseEndpoint(setting("CONNECT_ENDPOINT")) != nil,
			  let apiKey = setting("FIREBASE_API_KEY"),
			  let clientID = setting("GOOGLE_OAUTH_CLIENT_ID"),
			  let clientSecret = setting("GOOGLE_OAUTH_CLIENT_SECRET") else { return nil }
		self.apiKey = apiKey
		self.clientID = clientID
		self.clientSecret = clientSecret
	}

	// Google ID tokens belong in the form-encoded body, never in logs.
	func signInRequest(idToken: String, callbackURL: String) throws -> URLRequest {
		var endpoint = URLComponents()
		endpoint.scheme = "https"
		endpoint.host = "identitytoolkit.googleapis.com"
		endpoint.path = "/v1/accounts:signInWithIdp"
		endpoint.queryItems = [URLQueryItem(name: "key", value: apiKey)]

		var form = URLComponents()
		form.queryItems = [
			URLQueryItem(name: "id_token", value: idToken),
			URLQueryItem(name: "providerId", value: "google.com")
		]
		guard let url = endpoint.url, let body = form.percentEncodedQuery else { throw URLError(.badURL) }
		let payload = FirebaseIDPExchangeRequest(requestUri: callbackURL, postBody: body.replacingOccurrences(of: "+", with: "%2B"))
		var request = URLRequest(url: url)
		request.httpMethod = "POST"
		request.setValue("application/json", forHTTPHeaderField: "Content-Type")
		request.httpBody = try JSONEncoder().encode(payload)
		return request
	}

	func signIn(idToken: String, callbackURL: String) async throws -> FirebaseIDPExchangeResult {
		let request = try signInRequest(idToken: idToken, callbackURL: callbackURL)
		let (data, response) = try await URLSession.shared.data(for: request)
		guard let response = response as? HTTPURLResponse, (200...299).contains(response.statusCode) else {
			throw URLError(.badServerResponse)
		}
		return try JSONDecoder().decode(FirebaseIDPExchangeResult.self, from: data)
	}
}

private struct FirebaseIDPExchangeRequest: Encodable {
	let requestUri: String
	let postBody: String
	let returnSecureToken = true
	let returnIdpCredential = false
}

struct FirebaseIDPExchangeResult: Decodable {
	let idToken: String
	let localId: String
	let email: String
}
