-- Screen Sharing turns Option+Space into a nonbreaking space. Preserve the
-- three shortcuts before Cocoa translates them, then let Hyprland handle them
-- through the viewer's normal input connection, including its lock screen rules.
local M = {}
local bundle = 'com.apple.ScreenSharing'
local event = hs.eventtap.event
local keys = hs.keycodes.map
local consumed = false

local function isIrulan()
  local app = hs.application.frontmostApplication()
  if not app or app:bundleID() ~= bundle then return false end
  local window = app:focusedWindow()
  if not window or not window:isStandard() then return false end
  local title = window:title():lower()
  for host in title:gmatch('[%w._-]+') do
    if host == 'irulan' or host == 'irulan.rolfs.lan' then return true end
  end
  return false
end

local function translate(e)
  if e:getKeyCode() ~= keys.space then return false end
  if e:getType() == event.types.keyUp then
    local handled = consumed
    consumed = false
    return handled
  end
  if e:getProperty(event.properties.keyboardEventAutorepeat) ~= 0 then return consumed end
  local flags = e:getFlags()
  if flags.ctrl or flags.shift or flags.fn or not (flags.cmd or flags.alt) or not isIrulan() then
    consumed = false
    return false
  end
  local key = flags.cmd and (flags.alt and 'f15' or 'f13') or 'f14'
  consumed = true
  return true, { event.newKeyEvent({}, key, true), event.newKeyEvent({}, key, false) }
end

function M.start()
  if M.watcher then return end
  M.tap = hs.eventtap.new({event.types.keyDown, event.types.keyUp}, translate)
  local function update()
    local app = hs.application.frontmostApplication()
    if app and app:bundleID() == bundle then M.tap:start() else
      M.tap:stop()
      consumed = false
    end
  end
  M.watcher = hs.application.watcher.new(function(_, kind)
    if kind == hs.application.watcher.activated then update() end
  end):start()
  update()
end

return M
