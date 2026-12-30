import AgentMeterCore

/// Battery discharge for the entire computer. A missing sample contributes
/// neither zero watts nor an estimate of wall or per-process power.
enum PowerSensor {
  static func systemWatts() -> Double? {
    let watts = am_system_battery_watts()
    return watts.isFinite && watts > 0 ? watts : nil
  }
}
