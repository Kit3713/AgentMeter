[Setup]
AppId=io.github.kit3713.AgentMeter
AppName=AgentMeter
AppVersion={#Version}
AppPublisher=AgentMeter contributors
AppPublisherURL=https://github.com/Kit3713/AgentMeter
DefaultDirName={localappdata}\Programs\AgentMeter
DefaultGroupName=AgentMeter
PrivilegesRequired=lowest
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
DisableProgramGroupPage=yes
SetupIconFile=AgentMeter.ico
UninstallDisplayIcon={app}\AgentMeterDesktop.exe
OutputDir=..\..\dist
OutputBaseFilename=AgentMeter-{#Version}-Windows-x64-Setup
Compression=lzma2
SolidCompression=yes
CloseApplications=no
[Files]
Source: "..\..\qt-stage\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs
[Icons]
Name: "{autoprograms}\AgentMeter"; Filename: "{app}\AgentMeterDesktop.exe"
[Run]
Filename: "{app}\AgentMeterDesktop.exe"; Description: "Open AgentMeter"; Flags: nowait postinstall skipifsilent
