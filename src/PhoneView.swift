import SwiftUI

final class PhoneSender: ObservableObject {
  @Published private(set) var link: PhoneLink?
  @Published private(set) var message = ""
  @Published var draft = ""
  @Published var titles = false
  private var timer: Timer?, sending = false
  // Started only by the copy of AgentMeter that owns the collector, like Fleet polling.
  func start() {
    guard timer == nil else { return }
    refresh()
    timer = Timer.scheduledTimer(withTimeInterval:60,repeats:true) { [weak self] _ in self?.refresh() }
    timer?.tolerance = 5
  }
  func load() {
    let saved = PhoneLink.load()
    if saved != link { link = saved; message = "" }
    if let saved { draft = saved.host; titles = saved.titles }
  }
  func connect() {
    let next = PhoneLink(host:draft.trimmingCharacters(in:.whitespaces),titles:titles)
    guard next.valid else { message = PhoneFeed.Failure.name.rawValue; return }
    do { try next.save(); link = next; message = "Sending…"; refresh() }
    catch { message = "Could not save this computer." }
  }
  func off() {
    do { try PhoneLink.remove(); link = nil; message = "" }
    catch { message = "Could not turn the phone feed off." }
  }
  func refresh() {
    let saved = PhoneLink.load()
    if saved != link { link = saved }
    guard let saved, !sending else { return }
    sending = true
    DispatchQueue.global(qos:.utility).async {
      let result = PhoneFeed.send(saved)
      DispatchQueue.main.async {
        self.sending = false
        guard self.link == saved else { self.refresh(); return }
        switch result {
        case .success: self.message = "Sent "+Date().formatted(date:.omitted,time:.shortened)
        case .failure(let reason): self.message = reason.rawValue
        }
      }
    }
  }
}

struct PhoneSettings: View {
  @ObservedObject var phone: PhoneSender
  var body: some View {
    Text("Phone").font(.headline)
    Text("For one private address across machines, choose Fleet → Fleet aggregator on the always-on machine. Use the separate sender below only with the original phone relay.").foregroundStyle(soft)
    VStack(alignment:.leading,spacing:12) {
      HStack {
        TextField("Always-on computer, such as an SSH alias",text:$phone.draft).textFieldStyle(.roundedBorder)
          .onSubmit(phone.connect).disabled(phone.link != nil)
        if phone.link == nil { Button("Turn on",action:phone.connect).disabled(phone.draft.isEmpty) }
        else { Button("Turn off",action:phone.off) }
      }
      Toggle("Include session titles",isOn:Binding(get:{ phone.titles },set:{
        phone.titles = $0
        if phone.link != nil { phone.connect() }
      }))
      if !phone.message.isEmpty {
        Text(phone.message).foregroundStyle(phone.message.hasPrefix("Sen") ? accent : .orange)
      }
      Text("Once a minute, sends limits, token totals, savings, active agents and machine load over your existing SSH connection, for the [phone apps](https://github.com/Kit3713/AgentMeter/tree/main/Phone). This sender is outbound only. Session titles can reveal what you are working on. Turning this off leaves the last readings on that computer.")
        .font(.caption).foregroundStyle(soft).fixedSize(horizontal:false,vertical:true)
    }.toggleStyle(.switch).controlSize(.small).modifier(Panel()).onAppear(perform:phone.load)
  }
}
