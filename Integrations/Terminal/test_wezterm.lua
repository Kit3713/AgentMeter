local callback
package.preload.wezterm = function()
  return {
    home_dir = '/example home',
    on = function(name, fn) assert(name == 'update-status'); callback = fn end,
    format = function(parts) return parts[2].Text end,
    run_child_process = function(argv)
      assert(argv[1] == '/example home/.local/bin/agentmeter-terminal')
      assert(argv[3] == '--target=builder' and argv[4] == '--preset=quota')
      assert(argv[5] == '--forecast')
      return true, 'partial AM builder · cached 4s · partial · 20% left\n', ''
    end,
  }
end
local config = {}
local setup = dofile(arg[1])
setup(config, 'builder', 'quota')
assert(config.status_update_interval == 15000)
local result
callback({ set_right_status = function(_, value) result = value end })
assert(result == ' AM builder · cached 4s · partial · 20% left ')
