import Foundation

/// A calendar can recognize a time zone through ICU even when Foundation's
/// DateFormatter cannot convert its name through the host tzdata bridge.
/// On Linux this can abort the process for a valid alias (e.g. Godthab).
/// Render offset-adjusted wall time in UTC and append the observed offset
/// explicitly. Never use that shifted instant for measurement or ordering.
struct ReportClock {
  let zone:TimeZone
  private let formatter:DateFormatter
  private let includeOffset:Bool

  init(zone:TimeZone,format:String,offset:Bool = false) {
    self.zone = zone
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier:"en_US_POSIX")
    formatter.timeZone = TimeZone(secondsFromGMT:0)
    formatter.calendar = Calendar(identifier:.gregorian)
    formatter.dateFormat = format
    self.formatter = formatter
    includeOffset = offset
  }

  init(zone:TimeZone,date:DateFormatter.Style = .none,time:DateFormatter.Style) {
    self.zone = zone
    let formatter = DateFormatter()
    formatter.timeZone = TimeZone(secondsFromGMT:0)
    formatter.dateStyle = date
    formatter.timeStyle = time
    self.formatter = formatter
    includeOffset = false
  }

  func string(from instant:Date) -> String {
    let seconds = zone.secondsFromGMT(for:instant)
    let label = formatter.string(from:instant.addingTimeInterval(Double(seconds)))
    guard includeOffset else { return label }
    let magnitude = abs(seconds)
    let remainder = magnitude%60
    return label + (seconds < 0 ? " -":" +") +
      String(format:"%02d%02d",magnitude/3600,(magnitude%3600)/60) +
      (remainder == 0 ? "" : String(format:"%02d",remainder))
  }
}
