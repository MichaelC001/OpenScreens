import Foundation
import RDP

/// What to tell someone when a Remote Desktop connection does not work, or
/// ends: the Mac and iPhone apps' words.
enum Messages {
    static func describe(_ error: any Error) -> String {
        guard let error = error as? RDPError else {
            return "The computer could not be reached: \(error.localizedDescription)"
        }
        switch error {
        case .negotiationFailed(.sslNotAllowed):
            return "The computer only offers the old Remote Desktop security, which anyone on the network could read. Turn on Network Level Authentication for Remote Desktop on it."
        case .negotiationFailed:
            return "The computer turned down the security OpenScreens offered."
        case .tlsFailed(let detail):
            return "A protected connection to the computer could not be set up. \(detail)"
        case .serverIdentityMismatch:
            return "The computer could not prove it holds the key of its own certificate. Someone may be intercepting the connection."
        case .licensingRequired:
            return "This computer asks for a Remote Desktop licence, which OpenScreens cannot present yet. Windows that is not a Remote Desktop server needs none."
        case .redirected:
            return "The computer passed the connection on to another server, which OpenScreens cannot follow yet."
        case .ended(let reason):
            return endReason(reason) ?? "The computer ended the session (code \(String(format: "0x%X", reason)))."
        case .truncated(let detail), .malformed(let detail), .unsupported(let detail):
            return "The computer sent something OpenScreens could not read: \(detail)."
        case .authenticationFailed(let status):
            return signInFailure(status: status)
        case .accessDenied:
            return "The account signed in, but it may not use Remote Desktop on this computer. Add it to the Remote Desktop Users group there, or use an administrator's account."
        case .certificateRejected:
            return "The computer's certificate was not accepted."
        case .connectionClosed:
            return "The computer closed the connection."
        case .timedOut:
            return "The computer did not answer. Check that it is awake and reachable from this network."
        }
    }

    static func signInFailure(status: UInt32?) -> String {
        switch status {
        case NTStatus.passwordExpired, NTStatus.passwordMustChange:
            "The password has expired. Change it on the computer itself, then connect again."
        case NTStatus.accountLockedOut:
            "The account is locked after too many attempts. Try again later."
        case NTStatus.accountDisabled, NTStatus.accountExpired, NTStatus.accountRestriction,
             NTStatus.invalidLogonHours, NTStatus.invalidWorkstation, NTStatus.logonTypeNotGranted:
            "Windows did not let this account sign in from here. It may be turned off, have expired, or be limited to certain hours or computers."
        default:
            "The user name or password was not accepted."
        }
    }

    static func endReason(_ code: UInt32) -> String? {
        switch code {
        case 0x01: "The session was disconnected on the computer."
        case 0x02: "The session was signed out on the computer."
        case 0x03: "The session ended because it was idle for too long."
        case 0x04: "The session ended because nobody signed in in time."
        case 0x05: "Someone else connected to this session, here or from another device."
        case 0x07: "The computer turned the connection down."
        case 0x09: "This account may not use Remote Desktop on this computer."
        case 0x0B: "The session was disconnected from inside Windows."
        case 0x0C: "You signed out of Windows."
        default: nil
        }
    }

    static func describe(_ problem: RDPFolderProblem) -> String {
        switch problem {
        case .refused: "It did not accept this folder. Its settings may not allow any."
        case .cannotBeOpened: "This folder could not be opened. It may have been moved or deleted."
        }
    }

    static func phase(_ phase: RDPPhase) -> String {
        switch phase {
        case .negotiating: "Reaching the computer…"
        case .securing: "Securing the connection…"
        case .authenticating: "Signing in…"
        case .startingSession: "Starting the session…"
        }
    }
}
