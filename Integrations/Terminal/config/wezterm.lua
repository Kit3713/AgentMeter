-- Pass the same config table used by your existing WezTerm configuration.
local wezterm = require 'wezterm'
local colors = {
  fresh = '#78dfc5', attention = '#ffd189', partial = '#ffd189',
  stale = '#e2a684', unavailable = '#a5acbd', denied = '#ff9d94',
}

return function(config, target, preset)
  config.status_update_interval = 15000
  local args = {
    wezterm.home_dir .. '/.local/bin/agentmeter-terminal',
    '--style=status', '--target=' .. (target or '@local'),
    '--preset=' .. (preset or 'attention'),
  }
  if preset == 'quota' then
    table.insert(args, '--forecast')
  end
  wezterm.on('update-status', function(window)
    local ok, success, output = pcall(wezterm.run_child_process, args)
    local state, label
    if ok and success and output then
      state, label = output:match('^(%a+) ([^%c]*)%s*$')
    end
    if not label then label = 'AM · unavailable' end
    window:set_right_status(wezterm.format {
      { Foreground = { Color = colors[state] or '#a5acbd' } },
      { Text = ' ' .. label .. ' ' },
    })
  end)
end
