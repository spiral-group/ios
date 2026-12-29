//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (1.0.5, Brief 0088; backend `docs/API.md` § «Phone number and contact lookup»): the account's own number
// and the lookup of its contacts, over the wire. What a status or a body means is Rust's (`spiralPhoneLookupFailure`,
// `SpiralPhoneLookupRound`), so an answer goes back as it came.
//

import AgentPlatformClient
import Foundation
import MatrixRustSDK

/// A request to one of the phone routes.
nonisolated enum PhoneLookupRequest: Equatable, CustomStringConvertible, CustomDebugStringConvertible {
    /// `GET /me/phone`.
    case readNumber
    /// `PATCH /me/phone`: whether people who have the number find the account by it.
    case setFindable(Bool)
    /// `DELETE /me/phone`.
    case removeNumber
    /// `POST /contacts/lookup`, which the server counts against the day's limit.
    case lookup(hashes: [String])
    
    /// Without the hashes: a contact's is as good as the number.
    var description: String {
        switch self {
        case .readNumber: "readNumber"
        case .setFindable: "setFindable"
        case .removeNumber: "removeNumber"
        case .lookup(let hashes): "lookup(\(hashes.count))"
        }
    }

    var debugDescription: String {
        description
    }
}

nonisolated extension AgentPlatformService {
    /// The answer to one request, made once: only a refused token is refreshed and the request made again, which the server
    /// refuses before it counts anything.
    func phoneLookupAnswer(to request: PhoneLookupRequest) async -> SpiralPhoneLookupAnswer {
        do {
            let call = try Self.phoneLookupCall(request)
            let answer = try await client.answer(to: call.method, at: call.path, json: call.json)
            return .http(status: UInt16(clamping: answer.status),
                         body: String(decoding: answer.body, as: UTF8.self),
                         retryAfterS: answer.retryAfterSeconds.map { UInt32(clamping: $0) })
        } catch is EncodingError {
            return .notSent
        } catch {
            MXLog.warning("Phone lookup, \(request): no answer, \(PhoneLookupLog.kind(of: error))")
            return .noAnswer(mayHaveBeenSent: !Self.isSurelyNotSent(error))
        }
    }
    
    private static func phoneLookupCall(_ request: PhoneLookupRequest) throws -> (method: String, path: String, json: String?) {
        func json(_ body: some Encodable) throws -> String {
            try String(decoding: JSONEncoder().encode(body), as: UTF8.self)
        }
        return switch request {
        case .readNumber: ("GET", "/api/v1/me/phone", nil)
        case .setFindable(let isFindable): try ("PATCH", "/api/v1/me/phone", json(["discoverable": isFindable]))
        case .removeNumber: ("DELETE", "/api/v1/me/phone", nil)
        case .lookup(let hashes): try ("POST", "/api/v1/contacts/lookup", json(["hashes": hashes]))
        }
    }
    
    /// No connection was made, so nothing was counted.
    private static func isSurelyNotSent(_ error: Error) -> Bool {
        switch (error as? URLError)?.code {
        case .notConnectedToInternet, .cannotFindHost, .dnsLookupFailed, .cannotConnectToHost, .dataNotAllowed, .internationalRoamingOff,
             .callIsActive, .secureConnectionFailed:
            true
        default:
            false
        }
    }
}
