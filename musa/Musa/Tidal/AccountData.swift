import Foundation

/// Keeps what Musa saved for one Tidal account away from the next one.
///
/// Nothing is cleared at logout. Tidal can end a login by itself, and then
/// the same person logs in again and wants the saved lists back. It's cleared
/// when another account logs in, before anything of that account shows.
@MainActor
enum AccountData {
    /// The account that the saved data belongs to.
    static let userKey = "account.userID"

    private static var actions: [@MainActor () -> Void] = []

    /// `action` runs when another account logs in. Stores that keep data of
    /// the account in memory drop it there.
    static func onChange(_ action: @escaping @MainActor () -> Void) {
        actions.append(action)
    }

    /// Notes the login that was there when Musa started. Its saved data may
    /// be from a version that didn't note the account.
    static func remember(_ userID: Int) {
        guard UserDefaults.standard.object(forKey: userKey) == nil else { return }
        UserDefaults.standard.set(userID, forKey: userKey)
    }

    /// Called for each new login, before the session is stored. Without a
    /// noted account, nobody was logged in when Musa was updated, and the
    /// saved data may be anyone's.
    static func loggedIn(_ userID: Int) {
        guard UserDefaults.standard.object(forKey: userKey) as? Int != userID else { return }
        DiskCache.startNewAccount()
        UserDefaults.standard.set(userID, forKey: userKey)
        for action in actions { action() }
    }
}
