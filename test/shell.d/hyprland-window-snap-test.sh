#!/bin/bash

# SUPER + an arrow snaps a window on a floating workspace the way Win + an arrow
# does, and moves focus everywhere else. Runs default/hypr/window-snap.lua
# against a small model of Hyprland.

set -euo pipefail

source "$(dirname "${BASH_SOURCE[0]}")/base-test.sh"

require_command lua

tmpdir=$(mktemp -d)
trap 'rm -rf "$tmpdir"' EXIT

cat >"$tmpdir/fake.lua" <<'LUA'
package.path = os.getenv("ROOT") .. "/?.lua;" .. package.path

dispatched = {}
timers = {}
active = nil
floating_ids = { [1] = true }

package.loaded["default.hypr.workspace-modes"] = {
  floating = function(id) return floating_ids[tonumber(id)] == true end,
}

o = { bind_expressions = {} }

hl = {
  plugin = {},
  dsp = {
    focus = function(spec) return { focus = spec.direction or spec.window } end,
    window = {
      alter_zorder = function(spec) return { zorder = spec.mode } end,
      resize = function(spec) return { resize = spec } end,
      move = function(spec) return { move = spec } end,
      fullscreen = function(spec) return { fullscreen = spec.action } end,
    },
  },
  dispatch = function(dispatcher) dispatched[#dispatched + 1] = dispatcher end,
  exec_cmd = function(command) dispatched[#dispatched + 1] = { exec = command } end,
  timer = function(fn) timers[#timers + 1] = fn end,
  get_active_window = function() return active end,
  get_config = function(name)
    if name == "general.border_size" then return 2 end
    if name == "general.gaps_out" then return { top = 10, right = 10, bottom = 10, left = 10 } end
    if name == "general.gaps_in" then return { top = 5, right = 5, bottom = 5, left = 5 } end
  end,
}

snap = require("default.hypr.window-snap")

function check(condition, message)
  if not condition then error(message, 2) end
end

function step(h, v, direction)
  local next = snap.next(h, v, direction)
  if not next then return "none" end
  if next.action ~= "snap" then return next.action end
  return next.h .. "," .. next.v .. (next.monitor and " on " .. next.monitor or "")
end
LUA

run_lua() {
  ROOT="$ROOT" lua -e "dofile('$tmpdir/fake.lua')" -e "$1"
}

run_lua '
check(step(0, 0, "l") == "-1,0", "left from its own size snaps to the left half")
check(step(-1, 0, "u") == "-1,-1", "up from the left half snaps to the top-left quarter")
check(step(-1, -1, "r") == "1,-1", "right from the top-left quarter snaps to the top-right one")
check(step(-1, 0, "r") == "restore", "right from the left half gives the window its own size back")
check(step(0, 0, "u") == "maximize", "up from its own size maximizes")
check(step(-1, -1, "u") == "maximize", "up past the top maximizes")
check(step(0, 0, "d") == "minimize", "down from its own size minimizes")
check(step(1, 1, "d") == "minimize", "down past the bottom minimizes")
check(step(0, -1, "d") == "restore", "down from maximized restores")
check(step(0, -1, "u") == "none", "up from maximized stays maximized")
check(step(0, -1, "l") == "-1,0", "left from maximized snaps to the left half")
' || fail "an arrow takes a window between its own size, halves, quarters and maximized"
pass "an arrow takes a window between its own size, halves, quarters and maximized"

run_lua '
check(step(-1, 0, "l") == "1,0 on l", "left from the left half goes to the right half of the monitor on the left")
check(step(1, -1, "r") == "-1,-1 on r", "right from the top-right quarter goes to the top-left one of the monitor on the right")
' || fail "an arrow past a monitor edge carries the window to the facing half of the next one"
pass "an arrow past a monitor edge carries the window to the facing half of the next one"

run_lua '
local area = { x = 10, y = 34, w = 1900, h = 1036 }
local gap = { x = 10, y = 10 }
local edges = { border = 2, bar = 30 }
for _, place in ipairs({ { -1, 0 }, { 1, 0 }, { -1, -1 }, { 1, -1 }, { -1, 1 }, { 1, 1 } }) do
  local h, v = snap.place_of(snap.zone(area, place[1], place[2], gap, edges), area, gap, edges)
  check(h == place[1] and v == place[2], "a window filling " .. place[1] .. "," .. place[2] .. " is read back there")
end
local left = snap.zone(area, -1, 0, gap, edges)
check(left.x + left.w + 2 + 10 + 2 == snap.zone(area, 1, 0, gap, edges).x, "two halves sit as far apart as two tiles")
left.x = left.x + 20
local h, v = snap.place_of(left, area, gap, edges)
check(h == 0 and v == 0, "a window dragged out of its half is at its own size")
' || fail "a window is read back as snapped only while it fills a half or a quarter"
pass "a window is read back as snapped only while it fills a half or a quarter"

run_lua '
active = { floating = false, fullscreen = 0, workspace = { id = 2 }, monitor = {}, tags = {} }
snap.snap("l")()
check(#dispatched == 1 and dispatched[1].focus == "l", "a tiled window moves focus")
dispatched = {}
active = { floating = true, fullscreen = 0, workspace = { id = 2 }, monitor = {}, tags = {} }
snap.snap("r")()
check(#dispatched == 1 and dispatched[1].focus == "r", "a floating window on a tiled workspace moves focus")
' || fail "on a tiled workspace the arrows keep moving focus"
pass "on a tiled workspace the arrows keep moving focus"

run_lua '
local monitor = { name = "DP-1", x = 0, y = 0, width = 1920, height = 1080, scale = 1, transform = 0, reserved = { top = 24 } }
drag_sizes = {}
hl.plugin.hyprbars = { set_drag_size = function(address, w, h) drag_sizes[address] = w and (w .. "x" .. h) or nil end }
local window = { address = "0xabc", floating = true, fullscreen = 0, workspace = { id = 1 }, monitor = monitor, tags = {}, at = { x = 400, y = 300 }, size = { x = 900, y = 600 } }
hl.get_windows = function() return { window } end
snap.snap_to("0xabc", "nowhere")
check(#dispatched == 0, "an unknown place leaves the window be")
snap.snap_to("0xabc", "left")
local left = snap.zone({ x = 10, y = 34, w = 1900, h = 1036 }, -1, 0, { x = 10, y = 10 }, { border = 2, bar = 0 })
check(dispatched[1].resize.x == left.w and dispatched[1].resize.y == left.h, "the window takes the left half size")
check(dispatched[2].move.x == left.x and dispatched[2].move.y == left.y, "the window moves into the left half")
check(drag_sizes["0xabc"] == "900x600", "the titlebar plugin is told the size to give back on a drag")
dispatched = {}
snap.snap_to("0xabc", "top")
local top = snap.zone({ x = 10, y = 34, w = 1900, h = 1036 }, 0, -1, { x = 10, y = 10 }, { border = 2, bar = 0 })
check(dispatched[1].resize.x == top.w and dispatched[1].resize.y == top.h, "the top of an upright monitor is its whole width")
dispatched = {}
hl.get_window = function() return window end
for _, fn in ipairs(timers) do fn() end
check(dispatched[#dispatched - 1].zorder == "top" and dispatched[#dispatched].focus == "address:0xabc", "the dropped window comes to the front with the focus")
window.fullscreen = 1
brought = nil
o.bring_forward = function(address) brought = address end
dispatched = {}
timers[1]()
check(brought == "0xabc" and dispatched[1].focus == "address:0xabc", "a window dropped to maximize comes in front of the windows floating over it")
' || fail "a window dropped on an edge fills the place the plugin names"
pass "a window dropped on an edge fills the place the plugin names"

run_lua '
floating_ids[2] = true
local main = { name = "DP-3", x = 0, y = 0, width = 1920, height = 1080, scale = 1, transform = 0, reserved = { top = 24 }, active_workspace = { id = 1 } }
local side = { name = "DP-1", x = -1080, y = -420, width = 1920, height = 1080, scale = 1, transform = 1, reserved = { top = 24 }, active_workspace = { id = 2 } }
hl.get_monitor = function(name) return ({ ["DP-3"] = main, ["DP-1"] = side })[name] end
local window = { address = "0xabc", floating = true, fullscreen = 0, workspace = { id = 2 }, monitor = side, tags = {}, at = { x = -500, y = 300 }, size = { x = 900, y = 600 } }
hl.get_windows = function() return { window } end
snap.snap_to("0xabc", "left", "DP-3")
check(dispatched[1].move.workspace == "1", "the window goes back to the workspace of the monitor it was dropped on")
local left = snap.zone({ x = 10, y = 34, w = 1900, h = 1036 }, -1, 0, { x = 10, y = 10 }, { border = 2, bar = 0 })
check(dispatched[3].move.x == left.x and dispatched[3].move.y == left.y, "the window fills the left half of the monitor under the pointer")
' || fail "a window dropped at the edge between two monitors snaps on the one under the pointer"
pass "a window dropped at the edge between two monitors snaps on the one under the pointer"
