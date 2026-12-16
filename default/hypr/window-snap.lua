-- Snapping for floating workspaces, the way Windows snaps. SUPER + an arrow puts
-- the focused window in a half or a quarter of its monitor, maximizes it, gives
-- it back its own size, or minimizes it; every other workspace keeps the arrows
-- for moving focus. Dragging a window to a monitor's edge or corner snaps it
-- too: the titlebar plugin finds the place and names it to snap_to below.
--
-- Where a window stands is read back from where it is rather than remembered,
-- so a window dragged out of its half is simply floating again, and one put in
-- a half by hand counts as snapped. Only the size to come back to is kept, by
-- window address; after a config reload a window comes back at the size the
-- mode opens windows at instead.

local modes = require("default.hypr.workspace-modes")

local WORKSPACE_TAG = "omarchy-floating-workspace"
-- Hyprland can land a pixel off when scale rounds a size.
local TOLERANCE = 2

local M = {}

local restore = {}

local function sides(value)
  if type(value) == "number" then
    return { top = value, right = value, bottom = value, left = value }
  end

  return value or {}
end

local function tagged(window)
  for _, tag in ipairs(window.tags or {}) do
    if tag == WORKSPACE_TAG or tag == WORKSPACE_TAG .. "*" then
      return true
    end
  end

  return false
end

-- The part of the monitor windows snap into: inside the bar and anything else
-- that reserves an edge, and inside the outer gaps, as tiles are.
local function work_area(monitor)
  local width = math.floor(monitor.width / monitor.scale)
  local height = math.floor(monitor.height / monitor.scale)

  if (monitor.transform or 0) % 2 == 1 then
    width, height = height, width
  end

  local reserved = monitor.reserved or {}
  local gaps = sides(hl.get_config("general.gaps_out"))
  local left = (reserved.left or 0) + (gaps.left or 0)
  local top = (reserved.top or 0) + (gaps.top or 0)

  return {
    x = monitor.x + left,
    y = monitor.y + top,
    w = width - left - (reserved.right or 0) - (gaps.right or 0),
    h = height - top - (reserved.bottom or 0) - (gaps.bottom or 0),
  }
end

-- What Hyprland's position and size leave out: the border all around, and the
-- titlebar a floating workspace draws above the window.
local function frame(window)
  local border = hl.get_config("general.border_size") or 0
  local bar = 0

  if tagged(window) and hl.plugin.hyprbars then
    bar = hl.get_config("plugin.hyprbars.bar_height") or 0
  end

  return { border = border, bar = bar }
end

-- The box a window fills at a place, h and v each -1, 0 or 1: the left half, the
-- whole width or the right half, and the top half, the whole height or the bottom
-- half. Two windows side by side are as far apart as two tiles.
function M.zone(area, h, v, gap, edges)
  local function split(start, length, part, between)
    if part == 0 then
      return start, length
    end

    local first = math.floor((length - between) / 2)
    if part < 0 then
      return start, first
    end

    return start + first + between, length - first - between
  end

  local x, w = split(area.x, area.w, h, gap.x)
  local y, height = split(area.y, area.h, v, gap.y)

  return {
    x = x + edges.border,
    y = y + edges.border + edges.bar,
    w = w - edges.border * 2,
    h = height - edges.border * 2 - edges.bar,
  }
end

local PLACES = { { -1, 0 }, { 1, 0 }, { -1, -1 }, { 1, -1 }, { -1, 1 }, { 1, 1 } }

-- Which half or quarter a window fills, or 0, 0 when it fills none of them.
function M.place_of(box, area, gap, edges)
  for _, place in ipairs(PLACES) do
    local zone = M.zone(area, place[1], place[2], gap, edges)

    if math.abs(box.x - zone.x) <= TOLERANCE and math.abs(box.y - zone.y) <= TOLERANCE
      and math.abs(box.w - zone.w) <= TOLERANCE and math.abs(box.h - zone.h) <= TOLERANCE then
      return place[1], place[2]
    end
  end

  return 0, 0
end

-- Where an arrow takes a window from h, v. A maximized window is 0, -1 and one
-- at its own size 0, 0. Up past the top maximizes and down past the bottom
-- minimizes; left or right past a monitor's edge carries the window to the
-- facing half of the next monitor that way.
function M.next(h, v, direction)
  if direction == "u" or direction == "d" then
    local dv = direction == "u" and -1 or 1

    if h == 0 and v == -1 then
      return dv > 0 and { action = "restore" } or nil
    end

    local to = v + dv
    if h == 0 then
      to = v + dv * 2
    end

    if to < -1 then
      return { action = "maximize" }
    elseif to > 1 then
      return { action = "minimize" }
    end

    return { action = "snap", h = h, v = to }
  end

  local dh = direction == "l" and -1 or 1

  if h == 0 and v == -1 then
    return { action = "snap", h = dh, v = 0 }
  end

  -- Across the halves, a window passes through its own size on the way; across
  -- the quarters it goes straight from one to the other.
  local to = v == 0 and h + dh or (h == dh and h + dh or dh)

  if to < -1 or to > 1 then
    return { action = "snap", h = -dh, v = v, monitor = direction }
  elseif to == 0 then
    return { action = "restore" }
  end

  return { action = "snap", h = to, v = v }
end

local function box_of(window)
  return { x = window.at.x, y = window.at.y, w = window.size.x, h = window.size.y }
end

local function set_box(window, box)
  hl.dispatch(hl.dsp.window.resize({ x = box.w, y = box.h, relative = false, window = window }))
  hl.dispatch(hl.dsp.window.move({ x = box.x, y = box.y, relative = false, window = window }))
end

local function unmaximize(window)
  if (window.fullscreen or 0) == 1 then
    hl.dispatch(hl.dsp.window.fullscreen({ mode = "maximized", action = "unset", window = window }))
  end
end

local function gaps_between()
  local gaps = sides(hl.get_config("general.gaps_in"))
  return { x = (gaps.left or 0) + (gaps.right or 0), y = (gaps.top or 0) + (gaps.bottom or 0) }
end

-- The size floating windows open at, centered, for a window whose own size was
-- never seen.
local function opening_box(area, edges)
  local w = math.min(1100, math.floor(area.w * 0.64))
  local h = math.min(760, math.floor(area.h * 0.68))

  return {
    x = area.x + math.floor((area.w - w) / 2),
    y = area.y + math.floor((area.h - h) / 2) + edges.bar,
    w = w,
    h = h,
  }
end

-- A window comes back where it was, unless it has been carried to another
-- monitor since, where it comes back at its own size in the middle.
local function restored_box(window, monitor, area, edges)
  local kept = restore[window.address]

  if not kept then
    return opening_box(area, edges)
  elseif kept.monitor == monitor.name then
    return kept.box
  end

  local box = opening_box(area, edges)
  box.w = math.min(kept.box.w, area.w - edges.border * 2)
  box.h = math.min(kept.box.h, area.h - edges.border * 2 - edges.bar)
  box.x = area.x + math.floor((area.w - box.w) / 2)
  box.y = area.y + math.floor((area.h - box.h) / 2) + edges.bar
  return box
end

-- The titlebar plugin gives a snapped window its own size back when it is
-- dragged away, as Windows does. It is loaded only while something floats.
local function drag_size(window, box)
  local bars = hl.plugin.hyprbars
  if not (bars and bars.set_drag_size) then
    return
  end

  if box then
    bars.set_drag_size(window.address, box.w, box.h)
  else
    bars.set_drag_size(window.address)
  end
end

local function snap(window, step, monitor)
  local area = work_area(monitor)
  local edges = frame(window)

  if step.action == "maximize" then
    hl.dispatch(hl.dsp.window.fullscreen({ mode = "maximized", action = "set", window = window }))
  elseif step.action == "minimize" then
    hl.exec_cmd("omarchy-hyprland-window-minimize " .. window.address)
  elseif step.action == "restore" then
    unmaximize(window)
    set_box(window, restored_box(window, monitor, area, edges))
    restore[window.address] = nil
    drag_size(window, nil)
  else
    unmaximize(window)
    set_box(window, M.zone(area, step.h, step.v, gaps_between(), edges))
    local kept = restore[window.address]
    drag_size(window, kept and kept.box)
  end
end

local function snappable(window)
  if not window or not window.floating or (window.fullscreen or 0) == 2 or not window.monitor then
    return false
  end

  local id = window.workspace and window.workspace.id
  return modes.floating(id)
end

function M.snap(direction)
  local fn = function()
    local window = hl.get_active_window()

    if not snappable(window) then
      hl.dispatch(hl.dsp.focus({ direction = direction }))
      return
    end

    local monitor = window.monitor
    local h, v = 0, -1
    if (window.fullscreen or 0) ~= 1 then
      h, v = M.place_of(box_of(window), work_area(monitor), gaps_between(), frame(window))
    end

    local step = M.next(h, v, direction)
    if not step then
      return
    end

    -- Leaving its own size is the moment to keep it, to come back to.
    if h == 0 and v == 0 and step.action ~= "minimize" then
      restore[window.address] = { box = box_of(window), monitor = monitor.name }
    end

    if step.monitor then
      local target = hl.get_monitor(step.monitor)
      if not target then
        return
      end

      unmaximize(window)
      hl.dispatch(hl.dsp.window.move({ monitor = target.name }))

      -- A window carried onto a tiled workspace tiles there.
      local workspace = target.active_workspace
      if not modes.floating(workspace and workspace.id) then
        return
      end

      monitor = target
    end

    snap(window, step, monitor)
  end

  o.bind_expressions[fn] = "o.window_snap(" .. string.format("%q", direction) .. ")"
  return fn
end

-- A window dropped in place is the one the user is working with, so it ends up
-- in front with the focus, as on Windows. Hyprland raised it when the drag
-- began, but a window it maximizes is drawn under every floating window let
-- over it, and focus may have followed the pointer onto another window on the
-- way. The snap lands first; workspace-modes.lua puts a maximized window in
-- front of the rest when it has o.bring_forward.
local function bring_to_front(address)
  hl.timer(function()
    local window = hl.get_window("address:" .. address)
    if not window then
      return
    end

    if (window.fullscreen or 0) == 1 and o.bring_forward then
      o.bring_forward(address)
    else
      hl.dispatch(hl.dsp.window.alter_zorder({ mode = "top", window = "address:" .. address }))
    end

    hl.dispatch(hl.dsp.focus({ window = "address:" .. address }))
  end, { type = "oneshot", timeout = 1 })
end

local ZONES = {
  left = { -1, 0 },
  right = { 1, 0 },
  ["top-left"] = { -1, -1 },
  ["top-right"] = { 1, -1 },
  ["bottom-left"] = { -1, 1 },
  ["bottom-right"] = { 1, 1 },
  -- The halves of a monitor standing upright.
  top = { 0, -1 },
  bottom = { 0, 1 },
}

-- Whether a window is the size of a half or a quarter, wherever it is: one
-- dragged out of its half still is until it is resized.
local function snapped_size(box, area, gap, edges)
  for _, place in pairs(ZONES) do
    local zone = M.zone(area, place[1], place[2], gap, edges)
    if math.abs(box.w - zone.w) <= TOLERANCE and math.abs(box.h - zone.h) <= TOLERANCE then
      return true
    end
  end

  return false
end

-- A window dropped on a monitor's edge or corner, named by the titlebar
-- plugin's snap_command: left, right, top-left, top-right, bottom-left,
-- bottom-right, top, bottom or maximize. The monitor is the one under the
-- pointer: dropped at the edge between two monitors, most of the window can
-- hang over the other one, and Hyprland hands it that monitor's workspace.
function M.snap_to(address, zone, monitor_name)
  local window
  for _, candidate in ipairs(hl.get_windows()) do
    if candidate.address == address then
      window = candidate
      break
    end
  end

  if not snappable(window) or (zone ~= "maximize" and not ZONES[zone]) then
    return
  end

  local monitor = monitor_name and hl.get_monitor(monitor_name) or window.monitor
  if not monitor then
    return
  end

  if window.monitor and window.monitor.name ~= monitor.name then
    local workspace = monitor.active_workspace
    if not (workspace and modes.floating(workspace.id)) then
      return
    end

    hl.dispatch(hl.dsp.window.move({ workspace = tostring(workspace.id), follow = false, window = window }))
  end

  local area = work_area(monitor)
  local edges = frame(window)

  -- It was dragged from wherever it was, so only its size is kept, to come
  -- back to in the middle of its monitor.
  if (window.fullscreen or 0) ~= 1 and not snapped_size(box_of(window), area, gaps_between(), edges) then
    restore[window.address] = { box = box_of(window) }
  end

  if zone == "maximize" then
    snap(window, { action = "maximize" }, monitor)
  else
    snap(window, { action = "snap", h = ZONES[zone][1], v = ZONES[zone][2] }, monitor)
  end

  bring_to_front(window.address)
end

o.window_snap = M.snap
o.window_snap_to = M.snap_to

return M
