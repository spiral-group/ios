//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (1.0.5, Brief 0088; backend `docs/API.md` § «Phone number and contact lookup»): the page that confirms a phone
// number, and the finish with the code it comes back with.
//

import AgentPlatformClient
import Foundation
import OpenAPIRuntime

/// The answer to `POST /me/phone/complete`.
nonisolated enum PhoneLinkAnswer: Equatable {
    case linked
    /// The number came to another account less than 7 days ago; nothing changed.
    case taken
    /// Done, in a way only a newer app knows.
    case unknown
    case otherAccount
    case expired
    case tooManyTries
    case unauthorized
    /// Phone numbers are off on this server, or not for this account.
    case unavailable
    /// The server can't tell now: the same code can be sent again.
    case notNow(retryAfter: Duration?)
    case noAnswer
    case refused(status: Int)
}

extension AgentPlatformService {
    func createPhoneLink() async -> Result<IdentityPageLink, AgentPlatformError> {
        await withUnauthorizedRetry { [client, identityHost] in
            switch try await client.underlying.createPhoneLink() {
            case .ok(let ok):
                let body = try ok.body.json
                return Self.identityPageLink(body.url, returnNonce: body.returnNonce, identityHost: identityHost)
            case .unauthorized:
                return .failure(.unauthorized)
            case .forbidden:
                return .failure(.forbidden)
            case .notFound:
                return .failure(.notFound)
            case .internalServerError:
                return .failure(.serverError(status: 500))
            case .serviceUnavailable:
                return .failure(.serverError(status: 503))
            case .undocumented(statusCode: let code, _):
                return .failure(Self.mapUndocumented(code))
            }
        }
    }
    
    /// The client's own error holds the request, and so the code: only its kind goes into the log.
    func completePhone(code: PhoneLinkCode) async -> PhoneLinkAnswer {
        let recorder = RetryAfterRecorder()
        let answer = await RetryAfterRecorder.$current.withValue(recorder) {
            await withUnauthorizedRetry { [client] in
                do {
                    let output = try await client.underlying.completePhone(.init(body: .json(.init(code: code.value))))
                    let answer = Self.phoneLinkAnswer(output, retryAfter: recorder.seconds.map { .seconds($0) })
                    return answer == .unauthorized ? .failure(.unauthorized) : .success(answer)
                } catch {
                    MXLog.warning("Confirming a phone number: \(PhoneLookupLog.kind(of: error))")
                    // The server did it, and says so in a way this build can't read.
                    let isDone = (error as? ClientError)?.response?.status == .ok
                    return .success(isDone ? .unknown : .noAnswer)
                }
            }
        }
        return (try? answer.get()) ?? .unauthorized
    }
    
    private nonisolated static func phoneLinkAnswer(_ output: Operations.CompletePhone.Output, retryAfter: Duration?) -> PhoneLinkAnswer {
        switch output {
        case .ok(let ok):
            switch try? ok.body.json.result {
            case "linked": .linked
            case "taken": .taken
            default: .unknown
            }
        case .unauthorized: .unauthorized
        case .forbidden(let forbidden):
            (try? forbidden.body.applicationProblemJson)?._type == "/errors/phone-link-other-account" ? .otherAccount : .unavailable
        case .gone: .expired
        case .tooManyRequests: .tooManyTries
        case .internalServerError: .notNow(retryAfter: retryAfter)
        case .serviceUnavailable(let unavailable):
            (try? unavailable.body.applicationProblemJson)?._type == "/errors/phone-link-unavailable" ? .unavailable : .notNow(retryAfter: retryAfter)
        case .badRequest: .refused(status: 400)
        case .unsupportedMediaType: .refused(status: 415)
        case .unprocessableContent: .refused(status: 422)
        case .undocumented(statusCode: let status, _): status >= 500 ? .notNow(retryAfter: retryAfter) : .refused(status: status)
        }
    }
}
