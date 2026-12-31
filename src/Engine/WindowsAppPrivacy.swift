import Foundation
#if canImport(FoundationXML)
import FoundationXML
#endif
#if os(Windows)
import AgentMeterCore
#endif

/// Windows exposes a package's declared capabilities, not another app's
/// current grants. Desktop software can also use resources outside this model.
/// https://learn.microsoft.com/windows/apps/package-and-deploy/app-capability-declarations
/// https://support.microsoft.com/windows/privacy/windows-desktop-apps-and-privacy
enum WindowsAppPrivacy {
  typealias Fields = [String:String]
  private static let maximum = 256*1024
  private static let packages = ["codex-desktop":"OpenAI.Codex",
    "chatgpt":"OpenAI.ChatGPT-Desktop","claude-desktop":"Claude"]
  private static let desktop:Set<String> = ["claude-desktop","cursor","antigravity",
    "ollama","lmstudio","windsurf","gpt4all"]

  private static let schema = "http://schemas.microsoft.com/appx/manifest/"
  private static let foundation = schema+"foundation/windows10"
  private static let restricted = schema+"foundation/windows10/restrictedcapabilities"
  private static let uap = schema+"uap/windows10"
  private static let capture6 = uap+"/6"
  private static let capture11 = uap+"/11"
  private struct Declaration {
    let name:String
    let namespace:String
    let element:String
    let key:String
    let title:String
    let control:String
    let note:String
    let state:String
    init(_ name:String,_ namespace:String,_ key:String,_ title:String,_ control:String,
         _ note:String,device:Bool = false,state:String = "info") {
      self.name = name
      self.namespace = namespace
      element = device ? "DeviceCapability":"Capability"
      self.key = key
      self.title = title
      self.control = control
      self.note = note
      self.state = state
    }
  }
  private static let declarations = [
    Declaration("webcam",foundation,"camera","Camera","camera",
      "Check Camera in Windows privacy settings for video input.",device:true),
    Declaration("microphone",foundation,"microphone","Microphone","microphone",
      "Check Microphone in Windows privacy settings for audio input.",device:true),
    Declaration("location",foundation,"location","Location","privacy",
      "Check Location in Windows privacy settings.",device:true),
    Declaration("graphicsCapture",capture6,"screen","Screen capture","privacy",
      "The app can request a window or display through the Windows capture picker."),
    Declaration("graphicsCaptureProgrammatic",capture11,"screen-app","App-selected capture","privacy",
      "The package requests capture of windows or displays it selects.",state:"review"),
    Declaration("graphicsCaptureWithoutBorder",capture11,"screen-border","Borderless capture","privacy",
      "The package requests capture without the usual border.",state:"review"),
    Declaration("broadFileSystemAccess",restricted,"files","Broad file access","files",
      "Review File system in Windows privacy settings. This request covers files the user can access.",state:"review"),
    // https://learn.microsoft.com/uwp/schemas/appxpackage/uapmanifestschema/element-uap-capability
    Declaration("documentsLibrary",uap,"documents","Documents library","privacy",
      "Check Documents in Windows privacy settings. This request covers supported file types."),
    Declaration("picturesLibrary",uap,"pictures","Pictures library","privacy",
      "The package requests access to the Pictures library beyond individually selected files."),
    Declaration("videosLibrary",uap,"videos","Videos library","privacy",
      "The package requests access to the Videos library beyond individually selected files."),
    Declaration("musicLibrary",uap,"music","Music library","privacy",
      "The package requests access to the Music library beyond individually selected files."),
    Declaration("removableStorage",uap,"removable","Removable storage","privacy",
      "The package requests access to supported file types on removable devices."),
    Declaration("contacts",uap,"contacts","Contacts","privacy",
      "Check Contacts in Windows privacy settings for access to your address book."),
    Declaration("appointments",uap,"calendar","Calendar","privacy",
      "Check Calendar in Windows privacy settings for access to appointments."),
    Declaration("userAccountInformation",uap,"account","Account info","privacy",
      "The package requests access to Windows profile details such as your name or picture."),
    Declaration("runFullTrust",restricted,"desktop","Full-trust features","applications",
      "The package supports desktop features that can run with your user rights. This does not establish administrator access.",state:"limited"),
    Declaration("privateNetworkClientServer",foundation,"private-network","Private networks","applications",
      "The package requests incoming and outgoing connections on private networks."),
    Declaration("internetClientServer",foundation,"internet-server","Internet connections","applications",
      "The package requests incoming and outgoing Internet connections."),
    Declaration("internetClient",foundation,"internet","Internet client","applications",
      "The package requests outgoing Internet connections.")
  ]
  private static let vocabulary = Set(declarations.map(\.key))

  /// C checks the registered family, including the publisher ID. Check the
  /// manifest identity again before projecting any declarations. Only direct
  /// children of the package's Capabilities element count, in their own schema.
  private final class Manifest:NSObject,XMLParserDelegate {
    let name:String
    var fields = ["metadata":"msix"]
    var valid = true, identified = false, inCapabilities = false, seenCapabilities = false
    var depth = 0, nodes = 0
    init(_ name:String) { self.name = name }

    func parser(_ parser:XMLParser,didStartElement element:String,namespaceURI ns:String?,
                qualifiedName:String?,attributes attrs:[String:String] = [:]) {
      depth += 1
      nodes += 1
      guard depth <= 32,nodes <= 4096,attrs.count <= 128 else {
        valid = false
        parser.abortParsing()
        return
      }
      if depth == 1 {
        valid = valid && ns == foundation && element == "Package"
      } else if depth == 2,ns == foundation {
        if element == "Identity" {
          valid = valid && !identified && attrs["Name"] == name &&
            attrs["Publisher"]?.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty == false
          identified = true
        } else if element == "Capabilities" {
          valid = valid && !seenCapabilities
          seenCapabilities = true
          inCapabilities = true
        }
      } else if depth == 3,inCapabilities,let raw = attrs["Name"],
                let item = declarations.first(where:{ $0.namespace == ns && $0.element == element && $0.name == raw }) {
        fields[item.key] = "declared"
      }
    }

    func parser(_ parser:XMLParser,didEndElement elementName:String,namespaceURI:String?,qualifiedName:String?) {
      if depth == 2 { inCapabilities = false }
      depth -= 1
    }

    func parser(_ parser:XMLParser,parseErrorOccurred error:Error) { valid = false }
  }

  static func project(_ id:String,_ data:Data) -> Fields? {
    guard let name = packages[id],(1...maximum).contains(data.count),
          let text = String(data:data,encoding:.utf8),!text.utf8.contains(0),
          !text.contains("<!DOCTYPE"),!text.contains("<!ENTITY") else { return nil }
    let parser = XMLParser(data:data)
    let manifest = Manifest(name)
    parser.delegate = manifest
    parser.shouldProcessNamespaces = true
    parser.shouldResolveExternalEntities = false
    parser.externalEntityResolvingPolicy = .never
    guard parser.parse(),manifest.valid,manifest.depth == 0,manifest.identified else { return nil }
    return manifest.fields
  }

  /// Only fixed evidence kinds and declared flags may cross the Fleet boundary.
  static func allowed(_ id:String,_ fields:Fields) -> Bool {
    if fields["metadata"] == "win32" { return desktop.contains(id) && fields.count == 1 }
    guard packages[id] != nil,fields.count <= vocabulary.count+1 else { return false }
    if fields["metadata"] == "registered" { return fields.count == 1 }
    guard fields["metadata"] == "msix" else { return false }
    return fields.allSatisfy { key,value in
      key == "metadata" || (vocabulary.contains(key) && value == "declared")
    }
  }

  static func rows(_ id:String,_ fields:Fields) -> [ObjectMap] {
    guard allowed(id,fields) else { return [] }
    if fields["metadata"] == "win32" {
      return [["title":"Windows desktop app","value":"Product metadata matched","state":"limited",
        "control":"privacy","note":"The app’s install location and product name match. Windows may group desktop apps under one privacy switch. Check the app’s own settings too."]]
    }
    if fields["metadata"] == "registered" {
      return [["title":"Registered Windows package","value":"Declarations unavailable","state":"unknown",
        "control":"applications","note":"Windows lists the package for this user. Its manifest could not be verified. Check Installed apps and Windows privacy settings."]]
    }
    let requests = declarations.filter { fields[$0.key] == "declared" }
    var result:[ObjectMap] = [["title":"Windows app package",
      "value":requests.isEmpty ? "No matching declarations":"Manifest checked",
      "state":requests.isEmpty ? "unknown":"info","control":"privacy",
      "note":"The manifest describes requests. Current consent and actual use are unknown. Desktop features can have access beyond this list."]]
    for item in requests {
      result.append(["title":item.title,"value":"Declared","note":item.note,
                     "state":item.state,"control":item.control])
    }
    return result
  }

  static func capture(home:URL) -> [String:Fields] {
    #if os(Windows)
    guard home.standardizedFileURL == EngineContext.defaultHome.standardizedFileURL,
          ProcessInfo.processInfo.environment["AGENTMETER_TEST_HOME"] == nil else { return [:] }
    let apps:[(String,Int32)] = [
      ("codex-desktop",Int32(AM_APP_CODEX_DESKTOP)),("chatgpt",Int32(AM_APP_CHATGPT)),
      ("claude-desktop",Int32(AM_APP_CLAUDE_DESKTOP)),("cursor",Int32(AM_APP_CURSOR)),
      ("antigravity",Int32(AM_APP_ANTIGRAVITY)),("ollama",Int32(AM_APP_OLLAMA)),
      ("lmstudio",Int32(AM_APP_LMSTUDIO)),("windsurf",Int32(AM_APP_WINDSURF)),
      ("gpt4all",Int32(AM_APP_GPT4ALL))
    ]
    var reports = [String:Fields]()
    var bytes = [UInt8](repeating:0,count:maximum)
    for (id,app) in apps {
      var n = UInt32(maximum)
      if packages[id] != nil && bytes.withUnsafeMutableBufferPointer({ am_windows_app_package(app,$0.baseAddress,&n) }) {
        let fields = n > 0 && n <= maximum ? project(id,Data(bytes.prefix(Int(n)))) : nil
        reports[id] = fields ?? ["metadata":"registered"]
      } else if desktop.contains(id) && am_windows_app_desktop(app) {
        reports[id] = ["metadata":"win32"]
      }
    }
    return reports
    #else
    return [:]
    #endif
  }
}
