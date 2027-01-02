#!/bin/sh
# Build into a chosen prefix. Do not edit or execute the user's shell files.
set -eu
if [ "$#" -ne 1 ]; then
    echo 'Usage: sh install.sh /absolute/prefix' >&2
    exit 2
fi
prefix=$1
case "$prefix" in /*) ;; *) echo 'Choose an absolute prefix.' >&2; exit 2 ;; esac
bin=$prefix/bin/agentmeter-terminal
share=$prefix/share/agentmeter-terminal
if [ -e "$bin" ] || [ -L "$bin" ] || [ -e "$share" ] || [ -L "$share" ]; then
    echo 'A terminal helper or configuration folder exists already. Move it aside first.' >&2
    exit 1
fi
cd "$(dirname "$0")"
export GOTOOLCHAIN=local GOPROXY=off GOWORK=off CGO_ENABLED=0
stage=$(mktemp -d "${TMPDIR:-/tmp}/am-build.XXXXXXXX")
trap 'rm -rf -- "$stage"' EXIT
go build -p 2 -buildvcs=false -trimpath -ldflags='-s -w' -o "$stage/agentmeter-terminal" .
mkdir -p "$prefix/bin" "$prefix/share"
mkdir "$share"
for name in AgentMeter.py wezterm.lua starship.toml tmux.conf sketchybar-item.sh sketchybar-refresh.sh; do
    cp "config/$name" "$share/$name"
done
chmod 755 "$share/sketchybar-refresh.sh"
cp "$stage/agentmeter-terminal" "$bin"
echo 'Installed the helper and samples. Choose one integration in docs/terminal-widgets.md.'
