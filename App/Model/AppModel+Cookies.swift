import Foundation
import ContractKit

/// Cookies. Two kinds, both credentials, so both live in the Keychain (rule 8) and
/// never in the Overlay or `workspace.json`:
/// - a request's own cookies, set in its Headers tab or taken from a cURL command;
/// - its collection's jar: what servers set with `Set-Cookie`, sent back to the URLs
///   they belong to (off with Settings ▸ Workspace ▸ Store and send cookies).
extension AppModel {
    /// What Send adds to a request: its own cookies over its collection's jar.
    func cookies(forKey key: String) -> RequestCookies {
        let owner = collectionId(forRequestKey: key) ?? selectedCollectionId
        return RequestCookies(own: ownCookies(forKey: key),
                              jar: preferences.storesCookies ? owner.map(cookieJar) : nil)
    }

    func ownCookies(forKey key: String) -> [CookiePair] {
        _ = cookieRevision
        guard let stored = secrets.read(account: SecretAccount.cookies(key)) else { return [] }
        return (try? JSONDecoder().decode([CookiePair].self, from: Data(stored.utf8))) ?? []
    }

    func setOwnCookies(_ cookies: [CookiePair], forKey key: String) {
        let account = SecretAccount.cookies(key)
        if cookies.isEmpty {
            secrets.delete(account: account)
        } else if let data = try? JSONEncoder().encode(cookies) {
            secrets.save(String(decoding: data, as: UTF8.self), account: account)
        }
        cookieRevision += 1
    }

    /// Adds cookies to a request; one with the same name takes the new value.
    func addOwnCookies(_ cookies: [CookiePair], forKey key: String) {
        guard !cookies.isEmpty else { return }
        setOwnCookies(CookiePair.merging(ownCookies(forKey: key) + cookies), forKey: key)
    }

    // MARK: Jar

    func cookieJar(_ collectionId: String) -> CookieJar {
        if let jar = cookieJars[collectionId] { return jar }
        let jar = secrets.read(account: SecretAccount.cookieJar(collectionId)).map(CookieJar.init(archive:)) ?? CookieJar()
        cookieJars[collectionId] = jar
        return jar
    }

    /// The stored cookies a request to `url` would carry.
    func storedCookies(forKey key: String, url: String) -> [HTTPCookie] {
        _ = cookieRevision
        guard let owner = collectionId(forRequestKey: key), let url = URL(string: url) else { return [] }
        return cookieJar(owner).cookies(for: url)
    }

    func storedCookieCount(_ collectionId: String) -> Int {
        _ = cookieRevision
        return cookieJar(collectionId).cookies.count
    }

    func removeStoredCookie(_ cookie: HTTPCookie, collectionId: String) {
        cookieJar(collectionId).remove(cookie)
        cookieJarChanged(collectionId)
    }

    func clearStoredCookies(_ collectionId: String) {
        cookieJar(collectionId).removeAll()
        cookieJarChanged(collectionId)
    }

    /// Writes the jar to the Keychain after a response or an edit changed it.
    func cookieJarChanged(_ collectionId: String) {
        // A send that outlives its collection must not store its cookies again.
        guard clientData.collections.contains(where: { $0.id == collectionId }) else { return }
        let jar = cookieJar(collectionId)
        if jar.cookies.isEmpty {
            secrets.delete(account: SecretAccount.cookieJar(collectionId))
        } else {
            secrets.save(jar.archived(), account: SecretAccount.cookieJar(collectionId))
        }
        cookieRevision += 1
    }
}
