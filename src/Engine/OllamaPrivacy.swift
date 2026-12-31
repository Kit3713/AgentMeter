import Foundation

/// https://docs.ollama.com/faq
/// https://github.com/ollama/ollama/blob/main/envconfig/config.go
/// The documented user server file has one cloud switch. Host binding,
/// origins and request logging are launch settings outside this check.
enum OllamaPrivacy {
  private struct Settings:Decodable {
    let disabled:Bool?

    private struct Key:CodingKey {
      let stringValue:String
      var intValue:Int? { nil }
      init?(intValue:Int) { return nil }
      init?(stringValue:String) { self.stringValue = stringValue }
    }

    init(from decoder:Decoder) throws {
      let container = try decoder.container(keyedBy:Key.self)
      let name = "disable_ollama_cloud"
      // The server can match JSON field names without regard to case.
      // Ambiguous spellings cannot establish a reliable preference.
      let matches = container.allKeys.filter { $0.stringValue.lowercased() == name }
      guard let key = matches.first else { disabled = nil; return }
      guard matches.count == 1, key.stringValue == name else {
        throw DecodingError.dataCorruptedError(forKey:key,in:container,debugDescription:"Ambiguous cloud preference")
      }
      disabled = try container.decode(Bool.self,forKey:key)
    }
  }

  static func capture(home:URL) -> [String:String]? {
    do {
      guard let data = try AIClientPreferences.read("ollama",home:home) else { return nil }
      try AIClientPreferences.checkStructure(data)
      let preferences = try JSONDecoder().decode(Settings.self,from:data)
      guard let disabled = preferences.disabled else { return ["status":"empty"] }
      return ["status":"configured","cloud":disabled ? "disabled":"not-disabled"]
    } catch { return ["status":"unavailable"] }
  }

  static func allowed(_ fields:[String:String]) -> Bool {
    switch fields["status"] {
    case "configured": return fields.count == 2 && ["disabled","not-disabled"].contains(fields["cloud"] ?? "")
    case "empty","unavailable": return fields.count == 1
    default: return false
    }
  }

  static func rows(_ fields:[String:String]) -> [ObjectMap] {
    guard allowed(fields) else { return [] }
    let title = "Cloud models and web search"
    switch fields["cloud"] {
    case "disabled":
      return [["title":title,"value":"Disabled in user settings","state":"limited",
               "note":"Restart Ollama after changes. A server running under another account can use different settings."]]
    case "not-disabled":
      return [["title":title,"value":"No block in this setting","state":"review",
               "note":"Server startup settings can still disable cloud features. This preference does not show whether data was sent."]]
    default:
      let value = fields["status"] == "empty" ? "No saved preference":"Could not verify settings"
      return [["title":title,"value":value,"state":"unknown",
               "note":"Check the settings for the account running Ollama. The active server policy is unknown."]]
    }
  }
}
