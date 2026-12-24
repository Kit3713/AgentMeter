import Foundation
import Security

/// The address, the settings and the last good document. The address is in the keychain, which the app and its widget
/// share; each keeps its own copy of the last document.
enum Store {
  static let defaults = UserDefaults.standard
  private static var file: URL? {
    try? FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true).appendingPathComponent("feed.json")
  }
  private static let item: [CFString: Any] = [
    kSecClass: kSecClassGenericPassword, kSecAttrService: "biz.collver.aipocket", kSecAttrAccount: "address", kSecUseDataProtectionKeychain: true,
  ]
  static var address: String {
    get {
      var out: CFTypeRef?
      guard SecItemCopyMatching(item.merging([kSecReturnData: true]) { $1 } as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return "" }
      return String(decoding: d, as: UTF8.self)
    }
    set {
      SecItemDelete(item as CFDictionary)
      if newValue.isEmpty { return }
      SecItemAdd(item.merging([kSecValueData: Data(newValue.utf8), kSecAttrAccessible: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]) { $1 } as CFDictionary, nil)
    }
  }
  static func last() -> Feed? { file.flatMap { try? Data(contentsOf: $0) }.flatMap(Feed.parse) }
  static func save(_ data: Data) {
    guard let file else { return }
    #if os(iOS)
    try? data.write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    #endif
  }
  static func erase() {
    address = ""
    if let file { try? FileManager.default.removeItem(at: file) }
  }
}

/// Stays on the address the user typed: a redirect to another host is refused.
private final class SameHost: NSObject, URLSessionTaskDelegate {
  func urlSession(_ s: URLSession, task: URLSessionTask, willPerformHTTPRedirection r: HTTPURLResponse, newRequest q: URLRequest) async -> URLRequest? {
    guard let original=task.originalRequest?.url, let next=q.url, next.scheme=="https", next.host==original.host,
          (next.port ?? 443)==(original.port ?? 443),next.user==nil,next.password==nil else { return nil }
    return q
  }
}

enum FeedClient {
  private static let session: URLSession = {
    let c = URLSessionConfiguration.ephemeral
    c.timeoutIntervalForRequest = 10; c.timeoutIntervalForResource = 15
    c.requestCachePolicy = .reloadIgnoringLocalCacheData; c.urlCache = nil; c.httpShouldSetCookies = false
    return URLSession(configuration: c, delegate: SameHost(), delegateQueue: nil)
  }()
  /// The current document, saved for the widget and the next start. Nil when it can't be reached or read.
  static func load(_ url: URL, save: Bool = true) async -> Feed? {
    guard let (bytes,r)=try? await session.bytes(from:url), (r as? HTTPURLResponse)?.statusCode==200,
      r.expectedContentLength<=1_000_000 else { return nil }
    var data=Data()
    do {
      for try await byte in bytes {
        guard data.count<1_000_000 else { return nil }
        data.append(byte)
      }
    } catch { return nil }
    guard let f=Feed.parse(data) else { return nil }
    if save { Store.save(data) }
    return f
  }
}
