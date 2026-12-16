-- Minimized windows wait on special:minimized, a store the dock brings them
-- back from onto their original workspace. The store is never meant
-- to be looked at. Anything else that focuses a minimized window, such as an
-- app asking to be brought forward when a link opens in it, has Hyprland show
-- the whole store over the screen instead: the window stays above everything,
-- cannot be minimized again, and a window that opens meanwhile lands in the
-- store without the floating mode or a titlebar.
--
-- So a minimized window that gets focus comes back the way the dock brings it.
-- Hyprland focuses a window in the store whenever it shows it, so the store
-- never stays on screen.

local STORE = "minimized"
local STORE_WORKSPACE = "special:" .. STORE

local M = {}

local function in_store(window)
  return window ~= nil and window.workspace ~= nil and window.workspace.name == STORE_WORKSPACE
end

local function showing_store(monitor)
  local special = monitor and monitor.active_special_workspace
  return special ~= nil and special.name == STORE_WORKSPACE
end

-- Restoring a minimized window should not carry it across screens. An empty
-- workspace can disappear while its last window is minimized. In that case
-- use the current workspace on the same output, if it is still connected.
function o.minimized_workspace(window, fallback)
  for _, tag in ipairs(window and window.tags or {}) do
    local id = tonumber(tag:match("^omarchy%-minimized%-from%-(%d+)$"))
    if id and id > 0 then
      local workspace = hl.get_workspace(id)
      if workspace and workspace.monitor then
        return tostring(id)
      end

      local monitor = o.workspaces.monitor_for(id)
      local active = monitor and monitor.active_workspace
      if active and active.id > 0 then
        return tostring(active.id)
      end
    end
  end

  return fallback
end

function M.bring_back(window)
  local monitor = hl.get_active_monitor()
  local workspace = monitor and monitor.active_workspace
  if not workspace or workspace.id < 1 then
    return
  end

  hl.dispatch(hl.dsp.window.set_prop({ prop = "no_anim", value = "1", window = window }))
  hl.dispatch(hl.dsp.window.move({ workspace = o.minimized_workspace(window, tostring(workspace.id)), window = window }))

  -- Hyprland closes the store once its last window leaves; one still holding
  -- other minimized windows would stay over the screen.
  if showing_store(hl.get_active_monitor()) then
    hl.dispatch(hl.dsp.workspace.toggle_special(STORE))
  end

  hl.dispatch(hl.dsp.focus({ window = window }))
  hl.dispatch(hl.dsp.window.alter_zorder({ mode = "top", window = window }))

  hl.timer(function()
    hl.dispatch(hl.dsp.window.set_prop({ prop = "no_anim", value = "unset", window = window }))
  end, { type = "oneshot", timeout = 400 })
end

-- Focus is reported while Hyprland is still showing the store, first for the
-- window last focused there and then for the one asked for. Moving a window or
-- closing the store from inside that leaves Hyprland to finish showing a store
-- it no longer counts as shown: drawn over the screen with nothing to close it,
-- and the other window brought back too. So the window holding focus once
-- Hyprland is done is the one that comes back.
local pending = false

hl.on("window.active", function(window)
  if pending or not in_store(window) then
    return
  end

  pending = true
  hl.timer(function()
    pending = false
    local active = hl.get_active_window()
    if in_store(active) then
      M.bring_back(active)
    end
  end, { type = "oneshot", timeout = 1 })
end)

return M
