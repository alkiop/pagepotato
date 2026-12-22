--[[-- Quick settings: a sheet from the top edge, the same over every screen and book. ]]

local Device = require("device")
local NetworkMgr = require("ui/network/manager")
local kit = require("apps/margin/kit")
local system = require("apps/margin/system")
local theme = require("apps/margin/theme")

local Quick = {}

local LIGHT_STEPS = 20
local sheet

local function light(width, icon, label, value, low, high, set)
    local steps = math.min(high - low, LIGHT_STEPS)
    local slider = kit.slider(math.floor(width * 0.68), math.floor((value - low) / (high - low) * steps + 0.5), steps, function(at)
        set(low + math.floor((high - low) * at / steps + 0.5))
        sheet:update()
    end)
    return kit.spread(width, kit.row{ kit.icon(icon, theme.u(24)), kit.h("m"), kit.text(label, "body") }, slider, theme.u(52))
end

function Quick.show(app)
    sheet = kit.sheet(function(width)
        local powerd = Device:getPowerDevice()
        local col = kit.col{}
        if Device:hasFrontlight() then
            table.insert(col, light(width, "light", "Brightness", powerd:frontlightIntensity(), powerd.fl_min, powerd.fl_max,
                function(v) powerd:setIntensity(v) end))
        end
        if Device:hasNaturalLight() then
            table.insert(col, light(width, "warmth", "Warmth", powerd:toNativeWarmth(powerd:frontlightWarmth()),
                powerd.fl_warmth_min, powerd.fl_warmth_max, function(v) powerd:setWarmth(powerd:fromNativeWarmth(v)) end))
        end
        if #col > 0 then
            table.insert(col, kit.v("m"))
            table.insert(col, kit.rule(width))
            table.insert(col, kit.v("m"))
        end
        local function page(name)
            return function()
                sheet:onClose()
                app:push(require("apps/margin/screens/" .. name):new{})
            end
        end
        local network = NetworkMgr:isConnected() and (system.wifi.current() or {}).ssid
        local synced = app.syncing and "Syncing" or app.sync_error and "Last sync failed"
            or kit.ago(app.service.store:ns("sync").last_sync_at)
        local cell = math.floor(width / 3)
        table.insert(col, kit.row{
            kit.action(NetworkMgr:isConnected() and "wifi" or "wifi-off", "Wi-Fi", page("settings_wifi"),
                { width = cell, sub = network or NetworkMgr:isConnected() and "Connected" or "Not connected" }),
            kit.action("sync", "Sync now", function()
                if app.reading then require("apps/reader/readerui").instance.potato:syncNow() else app:sync("manual") end
            end, { width = cell, sub = synced }),
            kit.action("settings", "All settings", page("settings"), { width = cell, sub = "" }),
        })
        return col
    end, function() sheet = nil end, true)
end

--- Something it shows has changed.
function Quick.refresh()
    if sheet then sheet:update() end
end

function Quick.close()
    if sheet then sheet:onClose() end
end

return Quick
