import AgentMeterCore
import Foundation
#if !os(Linux) && canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// One opt-in release check. Every machine contacts the same fixed public
/// endpoints, irrespective of its installed software. A Fleet reporter only
/// contributes local evidence, never a URL or redirect target.
enum ReleaseHTTP {
  static let catalogs = [
    "agentmeter":"https://api.github.com/repos/Kit3713/AgentMeter/releases/latest",
    "codex":"https://registry.npmjs.org/@openai%2fcodex/latest",
    "claude":"https://registry.npmjs.org/@anthropic-ai%2fclaude-code/latest",
    "gemini":"https://registry.npmjs.org/@google%2fgemini-cli/latest",
    "ollama":"https://api.github.com/repos/ollama/ollama/releases/latest",
    "llama.cpp":"https://api.github.com/repos/ggml-org/llama.cpp/releases/latest",
    "vllm":"https://pypi.org/pypi/vllm/json",
    "mlx-lm":"https://pypi.org/pypi/mlx-lm/json",
    "lmstudio":"https://lmstudio.ai/download",
    "antigravity":"https://formulae.brew.sh/api/cask/antigravity.json",
    "antigravity-ide":"https://formulae.brew.sh/api/cask/antigravity-ide.json",
    "agy-mac-arm64":"https://antigravity-cli-auto-updater-974169037036.us-central1.run.app/manifests/darwin_arm64.json",
    "agy-mac-x64":"https://antigravity-cli-auto-updater-974169037036.us-central1.run.app/manifests/darwin_amd64.json",
    "agy-linux-arm64":"https://antigravity-cli-auto-updater-974169037036.us-central1.run.app/manifests/linux_arm64.json",
    "agy-linux-x64":"https://antigravity-cli-auto-updater-974169037036.us-central1.run.app/manifests/linux_amd64.json",
    "agy-windows-x64":"https://antigravity-cli-auto-updater-974169037036.us-central1.run.app/manifests/windows_amd64.json",
    "grok-legacy":"https://x.ai/cli/stable",
    "grok-unified":"https://x.ai/cli/unified/latest",
    "grok-unified-windows":"https://x.ai/cli/unified/latest-windows",
    "claude-desktop":"https://formulae.brew.sh/api/cask/claude.json",
    "chatgpt":"https://formulae.brew.sh/api/cask/chatgpt.json",
    "gemini-desktop":"https://formulae.brew.sh/api/cask/google-gemini.json",
    "vscode":"https://update.code.visualstudio.com/api/releases/stable",
    "opencode":"https://registry.npmjs.org/@opencode%2fcli/latest",
    "zed":"https://api.github.com/repos/zed-industries/zed/releases/latest",
    "copilot":"https://api.github.com/repos/github/copilot-cli/releases/latest",
    "gpt4all":"https://api.github.com/repos/nomic-ai/gpt4all/releases/latest",
    "cursor":"https://cursor.com/api/download?platform=darwin-arm64&releaseTrack=stable"
  ]
  static let assets = ["macOS-arm64.zip","macOS-arm64.pkg","Windows-x64-Setup.exe",
                       "Windows-x64-CLI.zip","Linux-x86_64.AppImage","Linux-x86_64-CLI.tar.gz"]
  static let unavailable = EngineFailure("The release could not be verified. Check the connection and try again.",2)
  static let maxCatalog = 2 * 1024 * 1024
  private static let maxAsset = 192 * 1024 * 1024

  static func allowed(version:String,asset:String) -> Bool {
    guard let parts = ReleaseVersion.components(version), parts.count == 3,
          parts.map(String.init).joined(separator:".") == version else { return false }
    return assets.contains { asset == "AgentMeter-\(version)-\($0)" }
  }
  static func catalog(_ key:String) throws -> Data {
    guard !StorageDevices.isolated, let address = catalogs[key], let url = URL(string:address) else { throw unavailable }
    #if os(Linux)
    var data = Data(count:maxCatalog)
    let size = data.withUnsafeMutableBytes { ptr -> Int in
      Int(am_release_read(address,ptr.bindMemory(to:UInt8.self).baseAddress,ptr.count,-1))
    }
    guard size > 0, size <= data.count else { throw unavailable }
    data.count = size
    return data
    #elseif canImport(FoundationNetworking) || canImport(Darwin)
    return try Reader(limit:maxCatalog).read(url)
    #else
    throw unavailable
    #endif
  }
  static func download(version:String,asset:String,to destination:URL) throws {
    guard !StorageDevices.isolated, allowed(version:version,asset:asset),destination.isFileURL,
          let url = URL(string:"https://github.com/Kit3713/AgentMeter/releases/download/v\(version)/\(asset)") else {
      throw unavailable
    }
    // The update manager owns a private, newly created staging directory.
    try Data().write(to:destination,options:.withoutOverwriting)
    do {
      let file = try FileHandle(forWritingTo:destination)
      defer { try? file.close() }
      #if os(Linux)
      let count = am_release_read(url.absoluteString,nil,maxAsset,file.fileDescriptor)
      guard count > 0, Int(count) <= maxAsset else { throw unavailable }
      #elseif canImport(FoundationNetworking) || canImport(Darwin)
      _ = try Reader(limit:maxAsset,file:file).read(url)
      #else
      throw unavailable
      #endif
      try file.synchronize()
    } catch {
      try? fm.removeItem(at:destination)
      throw unavailable
    }
  }

  #if !os(Linux) && (canImport(FoundationNetworking) || canImport(Darwin))
  private final class Reader:NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let limit:Int
    private let file:FileHandle?
    private var received = 0, redirects = 0
    private var bytes = Data(), success = false, failed = false
    private let done = DispatchSemaphore(value:0)
    private let delivery = NSLock()

    init(limit:Int,file:FileHandle? = nil) { self.limit = limit; self.file = file }
    func read(_ url:URL) throws -> Data {
      let time = file == nil ? 7.0 : 120.0
      let conf = URLSessionConfiguration.ephemeral
      conf.urlCache = nil
      conf.httpCookieStorage = nil
      conf.httpShouldSetCookies = false
      conf.urlCredentialStorage = nil
      conf.timeoutIntervalForResource = time
      conf.timeoutIntervalForRequest = min(20,time)
      let session = URLSession(configuration:conf,delegate:self,delegateQueue:nil)
      defer { session.invalidateAndCancel() }
      var request = URLRequest(url:url)
      request.setValue("AgentMeter release check",forHTTPHeaderField:"User-Agent")
      session.dataTask(with:request).resume()
      guard done.wait(timeout:.now()+time+1) == .success, success else {
        delivery.lock()
        failed = true
        delivery.unlock()
        throw unavailable
      }
      return bytes
    }

    func urlSession(_ session:URLSession,task:URLSessionTask,willPerformHTTPRedirection response:HTTPURLResponse,
                    newRequest request:URLRequest,completionHandler:@escaping (URLRequest?) -> Void) {
      guard file != nil, redirects == 0, [302,307].contains(response.statusCode), let url = request.url,
            url.scheme == "https",url.host == "release-assets.githubusercontent.com",
            url.user == nil,url.password == nil,url.port == nil,url.absoluteString.utf8.count <= 8192 else {
        completionHandler(nil)
        return
      }
      redirects += 1
      completionHandler(URLRequest(url:url))
    }

    func urlSession(_ session:URLSession,dataTask:URLSessionDataTask,didReceive data:Data) {
      delivery.lock()
      defer { delivery.unlock() }
      guard !failed, received <= limit - data.count else { failed = true; dataTask.cancel(); return }
      do {
        if let file { try file.write(contentsOf:data) } else { bytes.append(data) }
        received += data.count
      } catch { failed = true; dataTask.cancel() }
    }
    func urlSession(_ session:URLSession,task:URLSessionTask,didCompleteWithError error:Error?) {
      delivery.lock()
      success = error == nil && !failed && (task.response as? HTTPURLResponse)?.statusCode == 200 && received > 0
      delivery.unlock()
      done.signal()
    }
  }
  #endif
}
