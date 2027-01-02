# Sourced by the native app and standalone Swift test builds from the repo root.
# Keep these direct swiftc builds on the same engine sources as Package.swift.
engine_sources=(src/{Shared,Query,Impact,Archive,Drive,MacProbe,LinuxProbe,Machines,FleetPeer,Aggregator,PhoneFeed,Tokens,History,ReadLogs,Antigravity}.swift src/Engine/*.swift)
dashboard_sources=(src/{PhoneView,Views,LocalView,DirectFleet,Collector,Setup,Brand,Dashboard,ProviderView,DesktopPanel,WatchdogNotifications,DiagnosticOverview,PerformanceView,AIPrivacyView,PrivateReviewView,PrivateReviewApple}.swift)
for panel in Accessibility Analytics DeveloperChecks Execution Finance FleetControl FleetTools FleetSaved MachineDashboard MachineActivity MachineUsage MachineSystem Incidents Lab Operations Storage StorageAudit StorageWriter Watchdog; do
  dashboard_sources+=("src/${panel}View.swift")
done
dashboard_sources+=(src/GlanceView.swift src/GlanceLayouts.swift src/AppleWidgetBridge.swift Integrations/Apple/WidgetState.swift)
dashboard_sources+=(src/SecurityAlerts.swift src/AgentAccessView.swift)
engine_objects=()
compile_engine_support() {
  local scratch=$1 file object
  for file in SharedCore/*.c; do
    object="$scratch/$(basename "$file" .c).o"
    clang -O2 -I SharedCore/include -c "$file" -o "$object"
    engine_objects+=("$object")
  done
}
