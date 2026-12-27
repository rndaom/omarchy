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
pointer = { x = 0, y = 0 }
floating_ids = { [1] = true }

package.loaded["default.hypr.workspace-modes"] = {
  floating = function(id) return floating_ids[tonumber(id)] == true end,
  usable_area = function(monitor)
    return { x = monitor.x, y = monitor.y + monitor.reserved.top, width = monitor.width, height = monitor.height - monitor.reserved.top }
  end,
}

-- Hyprland moves, resizes and tags the window at once. Only what a test looks
-- for is kept: not the tags, nor the push against the screen's edges that
-- measures a window's frame.
local function apply(dispatcher)
  local spec = dispatcher.resize or dispatcher.move or dispatcher.tag
  local window = spec and spec.window
  if type(window) ~= "table" then
    return true
  end

  if dispatcher.tag then
    local name = spec.tag:sub(2)
    for index = #window.tags, 1, -1 do
      if window.tags[index] == name then table.remove(window.tags, index) end
    end
    if spec.tag:sub(1, 1) == "+" then table.insert(window.tags, name) end
    return false
  elseif dispatcher.resize then
    window.size = { x = spec.x, y = spec.y }
  elseif spec.direction == "up" then
    window.at = { x = window.at.x, y = window.monitor.y + window.monitor.reserved.top + 2 }
    return false
  elseif spec.direction == "left" then
    window.at = { x = window.monitor.x + 2, y = window.at.y }
    return false
  elseif spec.x then
    window.at = { x = spec.x, y = spec.y }
  end

  return true
end

o = { bind_expressions = {} }

hl = {
  plugin = {},
  dsp = {
    focus = function(spec) return { focus = spec.direction or spec.window } end,
    event = function() return {} end,
    window = {
      tag = function(spec) return { tag = spec } end,
      alter_zorder = function(spec) return { zorder = spec.mode } end,
      resize = function(spec) return { resize = spec } end,
      move = function(spec) return { move = spec } end,
      fullscreen = function(spec) return { fullscreen = spec.action } end,
    },
  },
  dispatch = function(dispatcher)
    if next(dispatcher) and apply(dispatcher) then dispatched[#dispatched + 1] = dispatcher end
  end,
  on = function() end,
  config = function() end,
  get_windows = function() return {} end,
  exec_cmd = function(command) dispatched[#dispatched + 1] = { exec = command } end,
  timer = function(fn) timers[#timers + 1] = fn end,
  get_active_window = function() return active end,
  get_cursor_pos = function() return { x = pointer.x, y = pointer.y } end,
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
  local h, v = snap.place_of(snap.zone(area, place[1], place[2], gap, edges), area, edges)
  check(h == place[1] and v == place[2], "a window filling " .. place[1] .. "," .. place[2] .. " is read back there")
end
local left = snap.zone(area, -1, 0, gap, edges)
check(left.x + left.w + 2 + 10 + 2 == snap.zone(area, 1, 0, gap, edges).x, "two halves sit as far apart as two tiles")
left.w = left.w + 200
local h, v, snapped = snap.place_of(left, area, edges)
check(h == -1 and v == 0 and snapped, "a half resized by hand is still the left one")
left.x, left.y = left.x + 20, left.y + 20
h, v, snapped = snap.place_of(left, area, edges)
check(h == 0 and v == 0 and not snapped, "a window dragged out of its half is at its own size")
' || fail "a window is read back as snapped only while it stands in a half or a quarter"
pass "a window is read back as snapped only while it stands in a half or a quarter"

# The titlebar plugin knows which windows go without a titlebar, and what the
# windows already snapped leave free.
run_lua '
local monitor = { name = "DP-1", x = 0, y = 0, width = 1920, height = 1080, scale = 1, transform = 0, reserved = { top = 24 } }
local window = { address = "0xabc", floating = true, fullscreen = 0, workspace = { id = 1 }, monitor = monitor, tags = { "omarchy-floating-workspace" }, at = { x = 400, y = 300 }, size = { x = 900, y = 600 } }
local other = { address = "0xdef", floating = true, fullscreen = 0, workspace = { id = 1 }, monitor = monitor, tags = { "omarchy-floating-workspace" }, at = { x = 100, y = 100 }, size = { x = 700, y = 500 } }
drag_sizes = {}
hl.plugin.hyprbars = {
  set_drag_size = function(address, w, h) drag_sizes[address] = w and (w .. "x" .. h) or nil end,
  frame = function(address) return 2, address == "0xabc" and 2 or 32, 2, 2 end,
  snap_box = function(address, zone)
    if zone == "bottom" then return 10, 557, 1900, 513 end
    return 965, 34, 945, 1036, "0xdef", 10, 34, 945, 1036
  end,
}
hl.get_windows = function() return { window, other } end
hl.get_window = function(selector) return selector == "address:0xdef" and other or window end
snap.snap_to("0xabc", "bottom")
check(window.at.y == 559 and window.size.y == 509, "no room is left for a titlebar the window does not have")
snap.snap_to("0xabc", "right-of-0xdef")
check(window.at.x == 967 and window.size.x == 941, "the window takes the place beside the other")
check(other.at.x == 12 and other.at.y == 66 and other.size.x == 941 and other.size.y == 1002, "the other window makes room, below its titlebar")
check(drag_sizes["0xdef"] == "700x500", "the other window keeps its own size to come back to")
' || fail "a window fills the box the titlebar plugin gives a place"
pass "a window fills the box the titlebar plugin gives a place"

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
check(dispatched[#dispatched - 1].focus == "address:0xabc" and dispatched[#dispatched].zorder == "top", "the dropped window comes to the front with the focus")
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

# Maximized, a window on a floating workspace is a floating window filling its
# screen, not the one window Hyprland lets a workspace maximize.
run_lua '
local monitor = { name = "DP-1", x = 0, y = 0, width = 1920, height = 1080, scale = 1, transform = 0, reserved = { top = 24 } }
local window = { address = "0xabc", floating = true, fullscreen = 0, workspace = { id = 1 }, monitor = monitor, tags = {}, at = { x = 400, y = 300 }, size = { x = 900, y = 600 } }
hl.get_window = function() return window end
local function maximized()
  for _, tag in ipairs(window.tags) do
    if tag == "omarchy-maximized" then return true end
  end
  return false
end
o.window_maximize("0xabc", "unset", true)
check(#dispatched == 0, "an app asking out of maximize is left unanswered")
o.window_maximize("0xabc", "toggle")
check(maximized() and window.fullscreen == 0, "a maximized window does not take the maximize of its workspace")
check(window.at.x == 2 and window.at.y == 26 and window.size.x == 1916 and window.size.y == 1052, "a maximized window fills its screen up to its border")
o.window_maximize("0xabc", "unset", true)
check(maximized(), "an app cannot take its window out of maximize")
window.at, window.size = { x = 600, y = 500 }, { x = 1000, y = 700 }
check(snap.maximized(window) and window.at.y == 26 and window.size.x == 1916, "a maximized window its app moved fills its screen again")
snap.button(true)
window.size = { x = 1916, y = 700 }
check(snap.maximized(window) and window.size.y == 700, "a window is left alone while it is resized by hand")
pointer.y = 400
snap.button(false)
check(not snap.maximized(window) and not maximized() and window.size.y == 700, "a maximized window resized by hand floats again")
for _, fn in ipairs(timers) do fn() end
window.at, window.size = { x = 400, y = 300 }, { x = 900, y = 600 }
o.window_maximize("0xabc", "toggle")
window.at, window.size = { x = 600, y = 500 }, { x = 900, y = 600 }
check(not snap.maximized(window) and not maximized(), "a maximized window dragged away at its own size floats again")
window.at = { x = 400, y = 300 }
snap.snap_to("0xabc", "left")
local left = { x = window.at.x, w = window.size.x }
o.window_maximize("0xabc", "toggle")
check(maximized() and window.size.x == 1916, "a window in a half is maximized from it")
o.window_maximize("0xabc", "toggle")
check(not maximized() and window.at.x == left.x and window.size.x == left.w, "a window maximized from a half goes back to it")
snap.snap("r")()
check(window.size.x == 900 and window.size.y == 600, "a window brought back from a half gets its own size back")
window.floating = false
dispatched = {}
o.window_maximize("0xabc", "toggle")
check(#dispatched == 1 and dispatched[1].fullscreen == "toggle", "a tiled window takes the maximize of Hyprland")
' || fail "a maximized window on a floating workspace is a floating window filling its screen"
pass "a maximized window on a floating workspace is a floating window filling its screen"
