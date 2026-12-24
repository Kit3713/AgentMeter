#include "AgentMeterCore.h"
#include <stdio.h>

#define RELEASE "https://github.com/Kit3713/AgentMeter/releases/download/v" AM_VERSION
#define BASE "AgentMeter-" AM_VERSION

static int label(const char *s,int dots) {
    if (!s || !*s || strlen(s)>32) return 0;
    for (int i=0;s[i];i++) {
        char c=s[i];
        if ((c>='a' && c<='z') || (c>='A' && c<='Z') || (c>='0' && c<='9')) continue;
        if (!i || (c!='-' && c!='_' && !(dots && c=='.'))) return 0;
    }
    return 1;
}

// Download only matching official packages on the selected target. No root,
// key copying, service enablement by default or overwriting installations.
static const char posix_install[]=
    "test ! -e \"$HOME/.local/bin/agentmeter\" && test ! -L \"$HOME/.local/bin/agentmeter\" || exit 42; "
    "tmp=$(mktemp -d); trap 'rm -rf -- \"$tmp\"' EXIT; cd \"$tmp\"; "
    "for f in SHA256SUMS \"$asset\"; do curl -q -fsSL --proto '=https' --proto-redir '=https' "
    "--max-time 90 -o \"$f\" '" RELEASE "/'\"$f\"; done; "
    "expected=$(awk -v f=\"$asset\" '$2==f {print $1}' SHA256SUMS); "
    "test ${#expected} -eq 64 || exit 43; "
    "actual=$($hash \"$asset\" | cut -d ' ' -f1); test \"$expected\" = \"$actual\" || exit 43; "
    "mkdir -p \"$HOME/.local/bin\"; ";
static const char linux_install[]=
    "test \"$(uname -m)\" = x86_64 || exit 44; "
    "dest=\"$HOME/.local/opt/agentmeter-" AM_VERSION "\"; test ! -e \"$dest\" || exit 42; "
    "asset=" BASE "-Linux-x86_64-CLI.tar.gz; hash=sha256sum; ";
static const char linux_unpack[]=
    "tar -xzf \"$asset\"; ./AgentMeter-CLI/agentmeter --version --json >/dev/null; "
    "mkdir -p \"$HOME/.local/opt\"; mv -n AgentMeter-CLI \"$dest\"; "
    "ln -s \"$dest/agentmeter\" \"$HOME/.local/bin/agentmeter\"; cd \"$HOME\"; ";
static const char mac_install[]=
    "test \"$(uname -m)\" = arm64 || exit 44; "
    "dest=\"$HOME/Applications/AgentMeter.app\"; test ! -e \"$dest\" || exit 42; "
    "asset=" BASE "-macOS-arm64.zip; hash='shasum -a 256'; ";
static const char mac_unpack[]=
    "ditto -x -k \"$asset\" .; codesign --verify --deep --strict -R='anchor apple generic and identifier \"io.github.kit3713.AgentMeter\"' AgentMeter.app; "
    "spctl --assess --type execute AgentMeter.app; mkdir -p \"$HOME/Applications\"; "
    "mv -n AgentMeter.app \"$dest\"; ln -s \"$dest/Contents/Helpers/agentmeter\" \"$HOME/.local/bin/agentmeter\"; cd \"$HOME\"; ";
static const char windows_install[]=
    "if($env:PROCESSOR_ARCHITECTURE -ne 'AMD64'){exit 44};"
    "$dest=Join-Path $env:LOCALAPPDATA 'Programs\\AgentMeter'; if(Test-Path -LiteralPath $dest){exit 42};"
    "$asset='" BASE "-Windows-x64-CLI.zip';$url='" RELEASE "/';"
    "$tmp=New-Item -ItemType Directory -Path (Join-Path $env:TEMP ([guid]::NewGuid().ToString()));"
    "try{$zip=Join-Path $tmp.FullName $asset;"
    "$sums=(Invoke-WebRequest -UseBasicParsing -TimeoutSec 30 -Uri ($url+'SHA256SUMS')).Content;"
    "if($sums -is [byte[]]){$sums=[Text.Encoding]::UTF8.GetString($sums)};"
    "$re='(?m)^([a-fA-F0-9]{64}) +'+[regex]::Escape($asset)+'\\r?$';"
    "if($sums -notmatch $re){exit 43};$digest=$Matches[1];"
    "Invoke-WebRequest -UseBasicParsing -TimeoutSec 90 -Uri ($url+$asset) -OutFile $zip;"
    "if((Get-FileHash -LiteralPath $zip -Algorithm SHA256).Hash -ne $digest){exit 43};"
    "Expand-Archive -LiteralPath $zip -DestinationPath $tmp.FullName;"
    "$null=New-Item -ItemType Directory -Path (Split-Path $dest) -Force;"
    "[IO.Directory]::Move((Join-Path $tmp.FullName 'AgentMeter-CLI'),$dest)"
    "}finally{Remove-Item -LiteralPath $tmp.FullName -Recurse -Force};";
static const char mac_service[]=
    "cli=$(command -v agentmeter); test -x \"$cli\" || exit 41; "
    "dir=\"$HOME/Library/LaunchAgents\"; mkdir -p \"$dir\"; "
    "unit=\"$dir/io.github.kit3713.AgentMeter.Fleet.plist\"; "
    "test ! -e \"$unit\" && test ! -L \"$unit\" || exit 42; "
    "usr=\"gui/$(id -u)\"; launchctl print \"$usr\" >/dev/null || exit 46; "
    "plutil -create xml1 \"$unit\"; "
    "plutil -insert Label -string io.github.kit3713.AgentMeter.Fleet \"$unit\"; "
    "plutil -insert ProgramArguments -json '[]' \"$unit\"; "
    "plutil -insert ProgramArguments.0 -string \"$cli\" \"$unit\"; "
    "plutil -insert ProgramArguments.1 -string fleet \"$unit\"; "
    "plutil -insert ProgramArguments.2 -string watch \"$unit\"; "
    "plutil -insert RunAtLoad -bool YES \"$unit\"; "
    "plutil -insert KeepAlive -bool YES \"$unit\"; "
    "plutil -insert ThrottleInterval -integer 30 \"$unit\"; "
    "launchctl bootstrap \"$usr\" \"$unit\" || exit 46; ";
static const char win_service[]=
    "$u=[Security.Principal.WindowsIdentity]::GetCurrent().Name;"
    "$t='AgentMeter Fleet '+$env:USERNAME;"
    "if(Get-ScheduledTask -TaskName $t -ErrorAction SilentlyContinue){exit 42};"
    "$a=New-ScheduledTaskAction -Execute $cli -Argument 'fleet watch';"
    "$g=New-ScheduledTaskTrigger -AtLogOn -User $u;"
    "$p=New-ScheduledTaskPrincipal -UserId $u -LogonType Interactive -RunLevel Limited;"
    "$s=New-ScheduledTaskSettingsSet -ExecutionTimeLimit ([TimeSpan]::Zero) -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries;"
    "$null=Register-ScheduledTask -TaskName $t -Action $a -Trigger $g -Principal $p -Settings $s;"
    "Start-ScheduledTask -TaskName $t;";
static const char linux_service[]=
    "unit=\"$HOME/.config/systemd/user/agentmeter-fleet.service\"; "
    "test -x \"$HOME/.local/bin/agentmeter\" || exit 41; "
    "mkdir -p \"$HOME/.config/systemd/user\"; "
    "(set -C; printf '%s\\n' '[Unit]' 'Description=AgentMeter fleet watcher' '[Service]' "
    "'ExecStart=%h/.local/bin/agentmeter fleet watch' 'Restart=on-failure' 'RestartSec=30' "
    "'[Install]' 'WantedBy=default.target' > \"$unit\") || exit 42; "
    "systemctl --user daemon-reload; systemctl --user enable --now agentmeter-fleet.service; "
    "systemctl --user is-active --quiet agentmeter-fleet.service; ";

int am_setup(char *out,size_t capacity,const char *os,const char *target,
             const char *hub,const char *peer,int install,int phone,int share,
             int link,int windows,int start) {
    if (!out || !os || !hub || !peer || !label(target,1) ||
        (*hub && !label(hub,0)) || (*peer && !label(peer,1)) ||
        (!!*hub != !!(phone || share)) || (!*peer && (link || windows)) ||
        (*peer && (!strcmp(target,peer) || !strcmp(hub,peer)))) return 0;
    const int win=!strcmp(os,"windows"),mac=!strcmp(os,"macos"),lin=!strcmp(os,"linux");
    if (!lin && !mac && !win) return 0;
    const char *invoke=win?"& $cli ":"agentmeter ";
    const char *check=win?" | Out-Null; if($LASTEXITCODE -ne 0){exit 45};":" >/dev/null || exit 45; ";
    char add[200]="",role[200]="";
    if (*peer) snprintf(add,sizeof(add),"%sfleet add %s%s%s --no-models%s",invoke,peer,link?" --hub":"",windows?" --windows":"",check);
    if (*hub) snprintf(role,sizeof(role),"%sfleet hub %s%s%s%s",invoke,hub,phone?" --phone":"",share?" --share":"",check);
    int n;
    if (win) n=snprintf(out,capacity,
        "$ErrorActionPreference='Stop';$ProgressPreference='SilentlyContinue';%s"
        "$cli=Join-Path $env:LOCALAPPDATA 'Programs\\AgentMeter\\agentmeter.exe';"
        "if(!(Test-Path -LiteralPath $cli)){$cli=(Get-Command agentmeter.exe -CommandType Application -ErrorAction SilentlyContinue).Source};"
        "if(!$cli){exit 41};& $cli --version --json | Out-Null;if($LASTEXITCODE -ne 0){exit 41};%s%s%s"
        "[Console]::Write('agentmeter-ok')",install?windows_install:"",add,role,start?win_service:"");
    else n=snprintf(out,capacity,
        "set -eu; umask 077; test \"$(uname -s)\" = %s || exit 44; "
        "PATH=\"$HOME/.local/bin:/opt/homebrew/bin:/usr/local/bin:$PATH\"; export PATH; %s%s%s"
        "agentmeter --version --json >/dev/null || exit 41; %s%s%sprintf agentmeter-ok",
        mac?"Darwin":"Linux",install?(mac?mac_install:linux_install):"",install?posix_install:"",
        install?(mac?mac_unpack:linux_unpack):"",add,role,start?(mac?mac_service:linux_service):"");
    return n>0 && (size_t)n<capacity;
}
