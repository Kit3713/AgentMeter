#!/bin/sh
# Source from sketchybarrc.
sketchybar --add item agentmeter right \
  --set agentmeter update_freq=15 icon='●' \
  script='exec "$HOME/.local/share/agentmeter-terminal/sketchybar-refresh.sh"'
