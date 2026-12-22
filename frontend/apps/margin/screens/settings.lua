--[[-- The Settings tab and its one-page screens. Longer ones have their own settings_*.lua. ]]

local Device = require("device")
local NetworkMgr = require("ui/network/manager")
local app = require("apps/margin/app")
local kit = require("apps/margin/kit")
local system = require("apps/margin/system")
local theme = require("apps/margin/theme")
local util = require("util")

local Settings = kit.Screen:extend{ tab = "settings" }

local function push(name) app:push(require("apps/margin/screens/" .. name):new{}) end

---------------------------------------------------------------------------
-- Light
---------------------------------------------------------------------------

local Light = kit.Screen:extend{ title = "Light" }

function Light:build(width)
    local powerd = Device:getPowerDevice()
    local content = kit.col{ kit.v("m") }
    local function slider(label, value, low, high, set)
        table.insert(content, kit.spread(width, kit.text(label, "body"),
            kit.text(math.floor((value - low) / (high - low) * 100 + 0.5) .. "%", "body", { color = theme.secondary })))
        table.insert(content, kit.v("s"))
        table.insert(content, kit.slider(width, value - low, high - low, function(v)
            set(v + low)
            self:update()
        end))
        table.insert(content, kit.v("l"))
    end
    if not Device:hasFrontlight() then return kit.note(width, "This device has no light.") end
    slider("Brightness", powerd:frontlightIntensity(), powerd.fl_min, powerd.fl_max,
        function(v) powerd:setIntensity(v) end)
    if Device:hasNaturalLight() then
        slider("Warmth", powerd:toNativeWarmth(powerd:frontlightWarmth()), powerd.fl_warmth_min, powerd.fl_warmth_max,
            function(v) powerd:setWarmth(powerd:fromNativeWarmth(v)) end)
    end
    return content
end

---------------------------------------------------------------------------
-- Sleep and power
---------------------------------------------------------------------------

local Sleep = kit.Screen:extend{ title = "Sleep and power" }
local MINUTES = { 2, 5, 10, 15, 30, 45 }

function Sleep:build(width)
    local powerd = Device:getPowerDevice()
    local content = kit.col{
        kit.item(width, "Battery", powerd:getCapacity() .. "%" .. (powerd:isCharging() and ", charging" or "")),
        kit.v("l"), kit.text("Sleep after", "strong"), kit.v("s"),
    }
    if not system.permissions.has("write_settings") then
        table.insert(content, kit.note(width, "To change when the screen sleeps, Android needs your permission once."))
        table.insert(content, kit.button("Allow", function()
            local ok, err = system.permissions.request("write_settings")
            if not ok then return kit.ask(err, { { "OK" } }) end
            self:update()
        end))
        return content
    end
    local current = system.getScreenTimeout()
    for _, minutes in ipairs(MINUTES) do
        table.insert(content, kit.choice(width, minutes .. " minutes", minutes == current, function()
            local ok, err = system.setScreenTimeout(minutes)
            if not ok then return kit.ask(err, { { "OK" } }) end
            self:update()
        end))
    end
    return content
end

function Sleep:onResume()
    self:update()
    return kit.Screen.onResume(self)
end

---------------------------------------------------------------------------
-- Account
---------------------------------------------------------------------------

local Account = kit.Screen:extend{ title = "Account" }

function Account:signOut()
    local queued = app.service.outbox:count()
    local message = "Sign out of BookOrbit? Downloaded books stay on this device."
    if queued > 0 then
        message = message .. " " .. (queued == 1 and "1 change hasn't" or queued .. " changes haven't")
            .. " been synced yet and will be sent when you sign in again."
    end
    kit.ask(message, { { "Cancel" }, { "Sign out", function()
        app.service:signOut()
        app:go("setup")
    end } })
end

function Account:build(width)
    local account = app.service.store:ns("account")
    local creds = app.service.config:credentials()
    return kit.col{
        kit.item(width, "Signed in as", account.name or creds.ko_user),
        kit.item(width, "Server", ((creds.server_url or ""):gsub("^https://", ""):gsub("/api/v1$", ""))),
        kit.item(width, "Sync username", creds.ko_user),
        kit.item(width, "Change sign-in", nil, function() push("signin") end),
        kit.item(width, "Sign out", nil, function() self:signOut() end),
    }
end

---------------------------------------------------------------------------
-- About
---------------------------------------------------------------------------

local About = kit.Screen:extend{ title = "About" }

local CREDITS = {
    "Potato is free software under the GNU Affero General Public License, version 3 (AGPL-3.0). It comes without any warranty. You may share and change it under the same licence.",
    "It is built on KOReader, © the KOReader authors, AGPL-3.0. The BookOrbit sync is derived from the BookOrbit plugin for KOReader, © the BookOrbit contributors, AGPL-3.0.",
    "Set in Literata, © The Literata Project Authors, and Source Sans 3, © Adobe. Both are under the SIL Open Font License 1.1.",
}

function About:build(width)
    local content = kit.col{
        kit.item(width, "Version", system.version()),
        kit.item(width, "Source code", "github.com/alkiop/pagepotato"),
        kit.item(width, "Device setup", nil, function() push("checklist") end),
        kit.v("l"),
    }
    for _, text in ipairs(CREDITS) do
        table.insert(content, kit.para(text, "prose", width))
        table.insert(content, kit.v("m"))
    end
    return content
end

---------------------------------------------------------------------------
-- The list
---------------------------------------------------------------------------

local function wifiValue()
    if not system.wifi.isEnabled() then return "Off" end
    local current = system.wifi.current()
    return current and current.ssid or NetworkMgr:isConnected() and "Connected" or "Not connected"
end

local function lightValue()
    local powerd = Device:getPowerDevice()
    if not Device:hasFrontlight() then return end
    if powerd:isFrontlightOff() then return "Off" end
    return math.floor((powerd:frontlightIntensity() - powerd.fl_min) / (powerd.fl_max - powerd.fl_min) * 100 + 0.5) .. "%"
end

function Settings:build(width)
    local timeout = system.getScreenTimeout()
    local free = util.diskUsage(app.service.ctx.download_dir).available
    local account = app.service.store:ns("account")
    local function page(Screen) return function() app:push(Screen:new{}) end end
    local function file(name) return function() push(name) end end
    return kit.col{
        kit.spread(width, kit.text("Settings", "title"), kit.h(0), theme.u(72)),
        kit.item(width, "Wi-Fi", wifiValue(), file("settings_wifi")),
        kit.item(width, "Light", lightValue(), page(Light)),
        kit.item(width, "Sleep and power", timeout and timeout .. " min", page(Sleep)),
        kit.item(width, "Sync", kit.ago(app.service.store:ns("sync").last_sync_at), file("settings_sync")),
        kit.item(width, "Storage", free and util.getFriendlySize(free) .. " free", file("settings_storage")),
        kit.item(width, "Updates", app.updater:available() and "Available" or nil, file("settings_updates")),
        kit.item(width, "Account", account.name, page(Account)),
        kit.item(width, "About", nil, page(About)),
    }
end

return Settings
