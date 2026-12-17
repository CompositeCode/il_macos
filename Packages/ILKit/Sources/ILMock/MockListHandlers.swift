import Foundation
import ILCore

extension MockInterlinedList {
    /// Routes for this feature area; return nil for operations it doesn't handle. Runs under `state.lock`.
    func handleLists(_ call: MockCall, me: String) -> MockReply? {
        switch call.operationID {
        default: return nil
        }
    }
}
