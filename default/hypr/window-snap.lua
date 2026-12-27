-- Snapping for floating workspaces, the way Windows snaps. SUPER + an arrow puts
-- the focused window in a half or a quarter of its monitor, maximizes it, gives
-- it back its own size, or minimizes it; every other workspace keeps the arrows
-- for moving focus. Dragging a window to a monitor's edge or corner snaps it
-- too: the titlebar plugin finds the place and names it to snap_to below.
--
-- Where a window stands is read back from where it is rather than remembered,
-- so a window dragged out of its half is simply floating again, and one put in
-- a half by hand, or resized there, counts as snapped. Only the size to come
-- back to is kept, in a tag on the window, which a config reload leaves alone.
--
-- Maximizing is a place like the others: the window stays an ordinary floating
-- window and is given the whole screen. Hyprland's own maximize holds a single
-- window per workspace and draws it under every floating window let over it,
-- whatever their order, so a second maximized window took the first one's size
-- away, and what was on screen stopped matching what a click reached. A tag
-- marks the window as maximized and another holds the box it was given, so one
-- moved or resized by hand since is simply floating again, and one moved by
-- anything else is put back.

local modes = require("default.hypr.workspace-modes")

local WORKSPACE_TAG = "omarchy-floating-workspace"
local MAXIMIZED_TAG = "omarchy-maximized"
-- Followed by the box maximizing gave the window, counted from its monitor's
-- corner, and how far its frame keeps it from the left and the top of the
-- screen: x_y_w_h_left_top.
local FILL_TAG = "omarchy-fill-"
-- Followed by the box the window comes back to and the monitor it was on:
-- x_y_w_h_monitor.
local RESTORE_TAG = "omarchy-restore-"
-- Hyprland can land a pixel off when scale rounds a size.
local TOLERANCE = 2

local M = {}

-- Where a snapped window was when it was maximized, to go back to.
local before = {}

-- The box a maximized window was found in when it was last filled again.
local refused = {}

-- Whether a mouse button is down, where the pointer was when it went down, and
-- whether it has just come up somewhere else.
local held, pressed_at, dropped = false, nil, false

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

-- The rest of the tag a window carries that starts with prefix.
local function tag_value(window, prefix)
  for _, tag in ipairs(window.tags or {}) do
    if tag:sub(1, #prefix) == prefix then
      return tag:sub(#prefix + 1)
    end
  end
end

local function set_tag(window, prefix, value)
  local held = tag_value(window, prefix)
  if held == value then
    return
  end

  if held then
    hl.dispatch(hl.dsp.window.tag({ tag = "-" .. prefix .. held, window = window }))
  end
  if value then
    hl.dispatch(hl.dsp.window.tag({ tag = "+" .. prefix .. value, window = window }))
  end
end

local function int(value)
  return math.floor(value + 0.5)
end

local function encode(box, rest)
  return string.format("%d_%d_%d_%d_%s", int(box.x), int(box.y), int(box.w), int(box.h), rest or "")
end

local function decode(value)
  local x, y, w, h, rest = (value or ""):match("^(%-?%d+)_(%-?%d+)_(%d+)_(%d+)_(.*)$")
  if x then
    return { x = tonumber(x), y = tonumber(y), w = tonumber(w), h = tonumber(h) }, rest
  end
end

-- Hyprland carries a floating window along with its workspace and its monitor,
-- keeping it as far from the monitor's corner as it was.
local function from_corner(box, monitor)
  return { x = box.x - (monitor.x or 0), y = box.y - (monitor.y or 0), w = box.w, h = box.h }
end

local function same(a, b)
  return math.abs(a.x - b.x) <= TOLERANCE and math.abs(a.y - b.y) <= TOLERANCE
    and math.abs(a.w - b.w) <= TOLERANCE and math.abs(a.h - b.h) <= TOLERANCE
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
-- titlebar a floating workspace draws above the window. Some windows go without
-- one, as an app that draws its own does, and only the plugin knows which.
local function frame(window)
  local bars = hl.plugin.hyprbars
  if bars and bars.frame then
    local left, top = bars.frame(window.address)
    if left then
      return { border = left, bar = top - left }
    end
  end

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

-- Which side of the monitor a window is snapped to, h and v as above, and
-- whether it is snapped at all. Two snapped windows can share a monitor
-- unevenly, so it goes by the edges a window stands against: a snapped one has
-- two or more of them.
function M.place_of(box, area, edges)
  local function at(a, b)
    return math.abs(a - b) <= TOLERANCE and 1 or 0
  end

  local left = at(box.x - edges.border, area.x)
  local right = at(box.x + box.w + edges.border, area.x + area.w)
  local top = at(box.y - edges.border - edges.bar, area.y)
  local bottom = at(box.y + box.h + edges.border, area.y + area.h)

  if left + right + top + bottom < 2 then
    return 0, 0, false
  end

  return right - left, bottom - top, true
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

-- Hyprland resizes a window about its centre and rounds the halves, so one that
-- crosses the zero coordinate on the way comes out a pixel large. Resized again
-- from where it belongs, it comes out right.
local function set_box(window, box)
  for _ = 1, 2 do
    hl.dispatch(hl.dsp.window.resize({ x = box.w, y = box.h, relative = false, window = window }))
    hl.dispatch(hl.dsp.window.move({ x = box.x, y = box.y, relative = false, window = window }))
    if window.size.x == box.w and window.size.y == box.h then
      break
    end
  end
end

-- The size a window comes back to when it leaves a half or the whole screen.
local function kept_size(window)
  local box, monitor = decode(tag_value(window, RESTORE_TAG))
  return box and { box = box, monitor = monitor ~= "" and monitor or nil }
end

local function keep_size(window, box, monitor)
  set_tag(window, RESTORE_TAG, box and encode(box, monitor))
end

-- A window can still hold Hyprland's own maximize: one a rule maximized as it
-- opened, or maximized on a tiled workspace before it was carried here.
local function leave_slot(window)
  if (window.fullscreen or 0) == 1 then
    hl.dispatch(hl.dsp.window.fullscreen({ mode = "maximized", action = "unset", window = window }))
  end
end

-- The dock keeps out of a maximized window's way, and hears of no tag changing.
local function mark(window, maximized)
  set_tag(window, MAXIMIZED_TAG, maximized and "" or nil)
  hl.dispatch(hl.dsp.event("omarchy-maximized"))
end

-- Stops counting a window as maximized, leaving it where it is.
local function release(window)
  leave_slot(window)
  before[window.address] = nil
  refused[window.address] = nil

  if tag_value(window, MAXIMIZED_TAG) or tag_value(window, FILL_TAG) then
    set_tag(window, FILL_TAG, nil)
    mark(window, false)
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
  local kept = kept_size(window)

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

local function snappable(window)
  if not window or not window.floating or (window.fullscreen or 0) == 2 or not window.monitor then
    return false
  end

  local id = window.workspace and window.workspace.id
  return modes.floating(id)
end

-- A large window can straddle screens. Its workspace owns the one it fills.
local function monitor_of(window)
  return window.workspace and window.workspace.monitor or window.monitor
end

-- Hyprland takes the pointer along with a window it moves or focuses by
-- dispatch, unless told not to; see omarchy-hyprland-window-minimize.
function M.without_warp(action)
  if hl.get_config("cursor.no_warps") then
    return pcall(action)
  end

  hl.config({ cursor = { no_warps = true } })
  local ok, result = pcall(action)
  hl.config({ cursor = { no_warps = false } })
  return ok, result
end

-- How far a window's frame keeps it from the left and the top of its screen:
-- the border, and the titlebar when it has one. Hyprland tells no window's
-- frame, and only the titlebar plugin knows which windows it leaves bare, so
-- the window is pushed against the top and the left and read back.
local function insets(window, area)
  local gaps = sides(hl.get_config("general.float_gaps"))
  for _, side in ipairs({ "top", "right", "bottom", "left" }) do
    if (gaps[side] or 0) < 0 then
      gaps = sides(hl.get_config("general.gaps_out"))
      break
    end
  end

  local ok = M.without_warp(function()
    hl.dispatch(hl.dsp.window.move({ direction = "up", window = window }))
    hl.dispatch(hl.dsp.window.move({ direction = "left", window = window }))
  end)
  local left = int(window.at.x - area.x - (gaps.left or 0))
  local top = int(window.at.y - area.y - (gaps.top or 0))

  if not ok or left < 0 or left > 64 or top < left or top > 200 then
    local edges = frame(window)
    return edges.border, edges.border + edges.bar
  end

  return left, top
end

-- The whole screen but the bar, with no gap around it, as Hyprland maximizes.
local function fill_box(area, left, top)
  return { x = area.x + left, y = area.y + top, w = area.width - left * 2, h = area.height - top - left }
end

-- keep is for a caller that has not kept the window's own size already.
local function fill(window, monitor, keep)
  leave_slot(window)

  local now = box_of(window)
  local _, _, snapped = M.place_of(now, work_area(monitor), frame(window))

  before[window.address] = snapped and { box = now, monitor = monitor.name } or nil
  if keep and not snapped then
    keep_size(window, now, monitor.name)
  end

  local area = modes.usable_area(monitor)
  local left, top = insets(window, area)
  local box = fill_box(area, left, top)
  set_box(window, box)
  set_tag(window, FILL_TAG, encode(from_corner(box, monitor), left .. "_" .. top))
  mark(window, true)

  local kept = kept_size(window)
  drag_size(window, kept and kept.box)
end

local snap

-- Whether a window tagged as maximized still is. Nothing tells when a window
-- is moved or resized, so it is judged by where it stands. Out of its box while
-- a mouse button is down, it is being dragged or resized by hand, and once the
-- button comes up it floats again. So does one out of its box at its own size:
-- the titlebar plugin takes a press on a titlebar before any binding sees it,
-- and gives a window dragged away its own size back. Anything else that moved
-- it has it filled again: its app, as an X11 app may place itself, its monitors
-- or the bar. One that will not take the size, as a dialog with a largest size
-- will not, is found where it was left the time before and goes back to its
-- own size.
local function settle(window)
  if tag_value(window, MAXIMIZED_TAG) ~= "" or (window.fullscreen or 0) ~= 0 or not snappable(window) then
    return false
  end

  local monitor = monitor_of(window)
  local stored, rest = decode(tag_value(window, FILL_TAG))
  local left, top = (rest or ""):match("^(%d+)_(%d+)$")

  -- An older Omarchy left only the tag, on a window waiting to be maximized again.
  if not left then
    fill(window, monitor, true)
    return true
  end

  local now = box_of(window)
  local moved = not same(from_corner(now, monitor), stored)
  local kept = kept_size(window)
  local own_size = kept ~= nil and now.w == kept.box.w and now.h == kept.box.h

  if moved and held then
    return true
  elseif moved and (dropped or own_size) then
    release(window)
    keep_size(window, nil)
    drag_size(window, nil)
    return false
  elseif moved and refused[window.address] == encode(now) then
    snap(window, { action = "restore" }, monitor)
    return false
  end

  refused[window.address] = moved and encode(now) or nil

  local box = fill_box(modes.usable_area(monitor), tonumber(left), tonumber(top))
  if not same(now, box) then
    set_box(window, box)
  end
  set_tag(window, FILL_TAG, encode(from_corner(box, monitor), rest))

  return true
end

function M.maximized(window)
  return settle(window)
end

function M.maximize(window)
  if snappable(window) and not M.maximized(window) then
    fill(window, monitor_of(window), true)
  end
end

-- A window maximized from a half goes back to it, and any other to its own size.
function M.unmaximize(window)
  local monitor = monitor_of(window)
  local back = before[window.address]

  if back and monitor and back.monitor == monitor.name then
    release(window)
    set_box(window, back.box)
    local kept = kept_size(window)
    drag_size(window, kept and kept.box)
  elseif monitor then
    snap(window, { action = "restore" }, monitor)
  end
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

-- The box a window takes at a place, and the window that makes room for it with
-- its box, if one does. The titlebar plugin shows the place while a window is
-- dragged there, so it says where that is: next to a window already snapped,
-- the space that one leaves. Without it a place is always a half or a quarter.
local function landing(window, zone, monitor)
  local function inner(target, x, y, w, h)
    local edges = frame(target)
    return {
      x = int(x + edges.border),
      y = int(y + edges.border + edges.bar),
      w = int(w - edges.border * 2),
      h = int(h - edges.border * 2 - edges.bar),
    }
  end

  local bars = hl.plugin.hyprbars
  if bars and bars.snap_box then
    local x, y, w, h, neighbor, nx, ny, nw, nh = bars.snap_box(window.address, zone, monitor.name)
    if x then
      local other = neighbor and hl.get_window("address:" .. neighbor)
      return inner(window, x, y, w, h), other, other and inner(other, nx, ny, nw, nh)
    end
  end

  local place = ZONES[zone]
  return place and M.zone(work_area(monitor), place[1], place[2], gaps_between(), frame(window))
end

local function zone_name(h, v)
  for name, place in pairs(ZONES) do
    if place[1] == h and place[2] == v then
      return name
    end
  end
end

snap = function(window, step, monitor)
  local area = work_area(monitor)
  local edges = frame(window)

  if step.action == "maximize" then
    fill(window, monitor, false)
  elseif step.action == "minimize" then
    hl.exec_cmd("omarchy-hyprland-window-minimize " .. window.address)
  elseif step.action == "restore" then
    release(window)
    set_box(window, restored_box(window, monitor, area, edges))
    keep_size(window, nil)
    drag_size(window, nil)
  else
    local box, neighbor, neighbor_box = landing(window, step.zone or zone_name(step.h, step.v), monitor)
    if not box then
      return
    end

    release(window)
    set_box(window, box)
    local kept = kept_size(window)
    drag_size(window, kept and kept.box)

    if neighbor then
      local _, _, snapped = M.place_of(box_of(neighbor), area, frame(neighbor))
      if not snapped then
        keep_size(neighbor, box_of(neighbor), monitor.name)
      end
      set_box(neighbor, neighbor_box)
      kept = kept_size(neighbor)
      drag_size(neighbor, kept and kept.box)
    end
  end
end

-- A window the user maximizes comes in front of the rest, with its dialogs.
local function raise(window)
  hl.dispatch(hl.dsp.window.alter_zorder({ mode = "top", window = "address:" .. window.address }))
  if o.bring_forward then
    o.bring_forward(window.address)
  end
end

function M.snap(direction)
  local fn = function()
    local window = hl.get_active_window()

    if not snappable(window) then
      hl.dispatch(hl.dsp.focus({ direction = direction }))
      return
    end

    local monitor = window.monitor
    local h, v, snapped = 0, -1, true
    if (window.fullscreen or 0) ~= 1 and not M.maximized(window) then
      h, v, snapped = M.place_of(box_of(window), work_area(monitor), frame(window))
      -- The arrows take the halves of a monitor standing upright as its own size.
      if h == 0 then
        v = 0
      end
    end

    local step = M.next(h, v, direction)
    if not step then
      return
    end

    -- Leaving its own size is the moment to keep it, to come back to.
    if not snapped and step.action ~= "minimize" then
      keep_size(window, box_of(window), monitor.name)
    end

    if step.monitor then
      local target = hl.get_monitor(step.monitor)
      if not target then
        return
      end

      release(window)
      hl.dispatch(hl.dsp.window.move({ monitor = target.name }))

      -- A window carried onto a tiled workspace tiles there.
      local workspace = target.active_workspace
      if not modes.floating(workspace and workspace.id) then
        return
      end

      monitor = target
    end

    snap(window, step, monitor)
    if step.action == "maximize" then
      raise(window)
    end
  end

  o.bind_expressions[fn] = "o.window_snap(" .. string.format("%q", direction) .. ")"
  return fn
end

-- A window dropped in place is the one the user is working with, so it ends up
-- in front with the focus, as on Windows. Hyprland raised it when the drag
-- began, but focus may have followed the pointer onto another window on the
-- way. The snap lands first.
local function bring_to_front(address)
  hl.timer(function()
    local window = hl.get_window("address:" .. address)
    if not window then
      return
    end

    hl.dispatch(hl.dsp.focus({ window = "address:" .. address }))
    raise(window)
  end, { type = "oneshot", timeout = 1 })
end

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
-- bottom-right, top, bottom or maximize; or on another window's edge, as
-- left-of-, right-of-, above- or below- and its address. The monitor is the one
-- under the pointer: dropped at the edge between two monitors, most of the
-- window can hang over the other one, and Hyprland hands it that monitor's
-- workspace.
function M.snap_to(address, zone, monitor_name)
  local window
  for _, candidate in ipairs(hl.get_windows()) do
    if candidate.address == address then
      window = candidate
      break
    end
  end

  local beside = zone:match("^left%-of%-0x") or zone:match("^right%-of%-0x") or zone:match("^above%-0x") or zone:match("^below%-0x")
  if not snappable(window) or not (zone == "maximize" or ZONES[zone] or beside) then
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
  local _, _, snapped = M.place_of(box_of(window), area, edges)
  if (window.fullscreen or 0) ~= 1 and not M.maximized(window) and not snapped
    and not snapped_size(box_of(window), area, gaps_between(), edges) then
    keep_size(window, box_of(window))
  end

  if zone == "maximize" then
    snap(window, { action = "maximize" }, monitor)
  else
    snap(window, { action = "snap", zone = zone }, monitor)
  end

  bring_to_front(window.address)
end

-- The titlebar's maximize button and a double click on it toggle, and so does
-- an app's own button, which the titlebar plugin passes on as toggle, set or
-- unset. An app asking out of maximize is left unanswered: Steam asks for it
-- unprompted, and shrank whenever it did. Only a floating window on a floating
-- workspace is maximized as a place; any other takes Hyprland's own maximize.
function M.set_maximized(address, action, from_app)
  local window = hl.get_window("address:" .. address)
  if not window then
    return
  end

  local mode = window.fullscreen or 0
  if from_app and (mode >= 2 or (window.fullscreen_client or 0) >= 2) then
    return
  end

  if mode >= 2 or not snappable(window) then
    hl.dispatch(hl.dsp.window.fullscreen({ mode = "maximized", action = action, window = "address:" .. address }))
    return
  end

  local maximized = mode == 1 or M.maximized(window)
  if action == "set" or (action == "toggle" and not maximized) then
    M.maximize(window)
    if not maximized and not from_app then
      raise(window)
    end
  elseif action == "toggle" then
    M.unmaximize(window)
  end
end

function M.toggle_maximized()
  local fn = function()
    local window = hl.get_active_window()
    if window then
      M.set_maximized(window.address, "toggle")
    end
  end

  o.bind_expressions[fn] = "o.window_maximize_toggle()"
  return fn
end

hl.on("window.close", function(window)
  if window and window.address then
    before[window.address] = nil
    refused[window.address] = nil
  end
end)

local function settle_all()
  for _, window in ipairs(hl.get_windows({ tag = MAXIMIZED_TAG })) do
    settle(window)
  end
end

local function settle_soon(timeout)
  hl.timer(settle_all, { type = "oneshot", timeout = timeout or 1 })
end

-- A mouse button going down or coming up. A maximized window out of its box
-- when the button comes up was dragged or resized if the pointer travelled.
-- Hyprland gives the focus back as the button comes up, which has the windows
-- looked at before the timer does.
function M.button(down)
  local at = hl.get_cursor_pos()

  if down then
    held, pressed_at = true, at
    return
  end

  dropped = pressed_at ~= nil and at ~= nil
    and (math.abs(at.x - pressed_at.x) > TOLERANCE or math.abs(at.y - pressed_at.y) > TOLERANCE)
  held, pressed_at = false, nil

  hl.timer(function()
    settle_all()
    dropped = false
  end, { type = "oneshot", timeout = 1 })
end

-- A maximized window that is tiled is no longer maximized, and has its own
-- size back when it floats again. The box it filled is left on it until then,
-- to tell it from a window that was tiled all along.
hl.on("window.update_state", function(window, changes)
  if not window or not changes or changes.float == nil or (window.fullscreen or 0) >= 2 then
    return
  end

  local maximized = tag_value(window, MAXIMIZED_TAG) ~= nil
  if not changes.float and maximized then
    before[window.address] = nil
    refused[window.address] = nil
    mark(window, false)
  elseif changes.float and not maximized and tag_value(window, FILL_TAG) then
    set_tag(window, FILL_TAG, nil)

    local monitor = monitor_of(window)
    if snappable(window) and monitor then
      set_box(window, restored_box(window, monitor, work_area(monitor), frame(window)))
    end
    keep_size(window, nil)
    drag_size(window, nil)
  end
end)

-- A monitor added, removed, resized or moved changes the screen a maximized
-- window fills, and can move the window with it. The bar coming or going
-- changes it too.
for _, event in ipairs({
  "workspace.move_to_monitor", "monitor.layout_changed", "monitor.added", "monitor.removed",
  "layer.opened", "layer.closed",
}) do
  hl.on(event, function()
    settle_soon()
  end)
end

-- The bar hides by giving up its edge of the screen, which Hyprland tells
-- nothing of and takes up a frame or more later, so the shell says when.
function M.refit()
  settle_soon(60)
  settle_soon(400)
end

o.window_snap = M.snap
o.window_snap_to = M.snap_to
o.window_maximize = M.set_maximized
o.window_maximize_toggle = M.toggle_maximized
o.window_refit = M.refit

return M
