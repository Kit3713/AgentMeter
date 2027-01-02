#!/bin/sh
# Fixed item name. Ignore click parameters, selected text and the active app.
row=$("$HOME/.local/bin/agentmeter-terminal" --target @local --preset quota --forecast --style status) || row='unavailable AM · unavailable'
state=${row%% *}
case "$state" in
  fresh) color=0xff78dfc5; mark='●' ;;
  attention|partial) color=0xffffd189; mark='◐' ;;
  stale|denied) color=0xffff9d94; mark='!' ;;
  *) color=0xffa5acbd; mark='○' ;;
esac
exec sketchybar --set agentmeter "icon=$mark" "icon.color=$color" "label=${row#* }"
