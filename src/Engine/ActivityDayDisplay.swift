import Foundation

extension ActivityDays {
  struct Line {
    let label:String
    let numbers:[Int?]
    let note:String
    var values:[Any] { numbers.map { $0 as Any? ?? NSNull() } }

    static func display(_ rows:[Line],fleet:Bool) -> [ObjectMap] {
      let maxValue = rows.flatMap(\.numbers).compactMap { $0 }.max() ?? 0
      return rows.map { row in
        let bars = row.numbers.map { n -> Double in
          guard let n else { return -1 }
          return Double(n)/Double(max(1,maxValue))
        }
        let cells = row.numbers.map { $0.map { $0.formatted() } ?? "—" }
        return ["label":row.label,"cells":cells,"bars":bars,"note":row.note]
      }
    }
  }

  static func document(dates:[Window],hosts:[Host],fleet:Bool,now:Int) -> ObjectMap {
    let zone = dates.first?.zone ?? calendar.timeZone
    let clock = ReportClock(zone:zone,time:.short)
    let title = fleet ? "Fleet" : (hosts.first?.name ?? "This computer")
    let columns = fleet ? ["Fleet"] + hosts.map(\.name) : ["Total","Excl. cache","Cached","Output","Local AI"]
    var observations = [ObjectMap](), lines = [Line](), patterns = [Line]()
    var cumulative = 0, known = 0
    for day in dates {
      let today = day.until == now+1
      let records = hosts.map { $0.days[day.start] }
      let eligible = hosts.indices.compactMap { idx in
        today && !hosts[idx].current ? nil : records[idx]
      }
      let total = eligible.isEmpty ? nil : eligible.reduce(0) { $0 + $1.total }
      if let total { cumulative += total; known += 1 }
      let cells:[Int?]
      var note:String
      if fleet {
        cells = [total] + hosts.indices.map { i in
          today && !hosts[i].current ? nil : records[i]?.total
        }
        note = "\(eligible.count) of \(hosts.count) reporting"
        if eligible.contains(where:\.partial) { note += " · Partial" }
      } else if let n = records.first ?? nil {
        cells = n.fields.map { Optional($0) }
        let source = ["archive":"Archive","sync":"Synced","snapshot":"Snapshot"][n.source] ?? "Report"
        note = source + " · " + clock.string(from:dateAt(n.observed))
        if hosts.first?.current == false { note += " · Historical" }
        if n.partial { note += " · Partial" }
      } else {
        cells = Array(repeating:nil,count:columns.count)
        note = "No reading"
      }
      if today { note += " · Today" }
      lines.append(Line(label:day.date + " · " + names[day.weekday].prefix(3),numbers:cells,note:note))
      let rows:[Any] = records.map { $0?.json as Any? ?? NSNull() }
      observations.append(["date":day.date,"start":day.start,"until":day.until,"weekday":day.weekday+1,
        "reporting":eligible.count,"total":total as Any? ?? NSNull(),"hosts":rows])
    }
    var weekdayRows = [ObjectMap]()
    for weekday in 0..<7 {
      // Today is never training evidence for what a complete day looks like.
      let matches = dates.indices.filter { dates[$0].weekday == weekday && dates[$0].until <= now }
      var numbers = [Int?](), counts = [Int]()
      for c in columns.indices {
        let measured = matches.compactMap { lines[$0].numbers[c] }
        counts.append(measured.count)
        numbers.append(measured.isEmpty ? nil : Int((Double(measured.reduce(0,+))/Double(measured.count)).rounded()))
      }
      let count = counts.first ?? 0
      let hint = count == 0 ? "No prior readings" : "\(count) of \(matches.count) prior dates"
      let line = Line(label:names[weekday],numbers:numbers,note:hint)
      patterns.append(line)
      weekdayRows.append(["weekday":weekday+1,"averages":line.values,"days":counts])
    }
    var notes = [
      "Weekdays show the average recorded tokens per observed date, excluding today. Blank dates have no reading.",
      "Token totals include cache reads. Local AI is included when its usage feed records responses."
    ]
    if fleet || hosts.first?.name != "This computer" {
      notes.append("Fleet keeps up to 30 days. A snapshot covers only the reported part of that day. Synchronized minutes and snapshots never add to one another.")
      notes.append("Only snapshots with matching day boundaries are compared. A usage history grant allows synchronized minutes across time zones.")
    }
    if fleet {
      notes.append("Today excludes offline machines. Earlier totals use the machines that reported that day. The same work logged on two computers can appear twice.")
    }
    let amount = known > 0 ? "\(cumulative.formatted()) recorded tokens" : "No readings in the total"
    let summary = "\(amount) · \(known) of \(dates.count) dates"
    let calendarClock = ReportClock(zone:zone,date:.medium,time:.short)
    let display:ObjectMap = ["title":title + " · Day history","summary":summary,"columns":columns,
      "subtitle":zone.identifier + " · " + calendarClock.string(from:dateAt(now)),
      "dates":Line.display(lines,fleet:fleet),"weekdays":Line.display(patterns,fleet:fleet),"notes":notes]
    return ["schema":1,"asOf":now,"scope":fleet ? "fleet":"machine","timezone":zone.identifier,
      "hosts":hosts.map(\.json),"dates":observations,"columns":columns,"weekdays":weekdayRows,"display":display]
  }

  static func text(_ result:ObjectMap) -> String {
    guard let panel = result["display"] as? ObjectMap else { return "No day history available." }
    let columns = panel["columns"] as? [String] ?? []
    var lines = ["title","subtitle","summary"].compactMap { panel[$0] as? String }
    for key in ["dates","weekdays"] {
      lines.append(([key == "dates" ? "Date":"Weekday"] + columns + ["Coverage"]).joined(separator:"\t"))
      for row in panel[key] as? [ObjectMap] ?? [] {
        let cells = [row["label"] as? String ?? ""] + (row["cells"] as? [String] ?? [])
        lines.append((cells + [row["note"] as? String ?? ""]).joined(separator:"\t"))
      }
    }
    return (lines + (panel["notes"] as? [String] ?? [])).joined(separator:"\n")
  }
}
