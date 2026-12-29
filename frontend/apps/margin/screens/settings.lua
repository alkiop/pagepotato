--[[-- Settings, opened from the menu icon, and its one-page screens. Longer ones have their own files. ]]

local CenterContainer = require("ui/widget/container/centercontainer")
local Device = require("device")
local Geom = require("ui/geometry")
local NetworkMgr = require("ui/network/manager")
local Checklist = require("apps/margin/screens/checklist")
local Defaults = require("apps/margin/reader/defaults")
local Requests = require("apps/margin/bookorbit/requests")
local app = require("apps/margin/app")
local hooks = require("apps/margin/hooks")
local kit = require("apps/margin/kit")
local system = require("apps/margin/system")
local theme = require("apps/margin/theme")
local util = require("util")

local Settings = kit.Screen:extend{ title = "Settings", live = true }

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
-- Sleep
---------------------------------------------------------------------------

local Sleep = kit.Screen:extend{ title = "Sleep" }
local MINUTES = { 2, 5, 10, 15, 30, 45 }

local function minutesText(minutes)
    return minutes == math.huge and "Never" or minutes <= 1 and "1 minute" or minutes .. " minutes"
end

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
    local choices = { unpack(MINUTES) }
    -- Set in Android to something we don't offer.
    if current and not util.arrayContains(MINUTES, current) then table.insert(choices, current) end
    table.sort(choices)
    for _, minutes in ipairs(choices) do
        table.insert(content, kit.choice(width, minutesText(minutes), minutes == current, function()
            if minutes == current then return end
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
-- Reading
---------------------------------------------------------------------------

local Reading = kit.Screen:extend{ title = "Text and page" }

function Reading:build(width)
    local function set(key, value)
        Defaults.set(key, value)
        self:update()
    end
    local function stepper(label, key)
        local levels, at = Defaults.LEVELS[key], Defaults.level(key)
        local function side(text, to, align)
            return kit.target(kit.text(text, "title", { color = levels[to] and theme.black or theme.border }),
                function() if levels[to] then set(key, levels[to]) end end, nil, align)
        end
        return kit.item(width, label, kit.row{
            side("\u{2212}", at - 1),
            CenterContainer:new{ dimen = Geom:new{ w = theme.u(72), h = theme.touch },
                kit.text(at .. " of " .. #levels, "body", { color = theme.secondary }) },
            side("+", at + 1, "right"),
        })
    end
    local every = Defaults.get("refresh_every")
    local align, bold = Defaults.get("align"), Defaults.get("bold")
    return kit.col{
        kit.item(width, "Font", Defaults.get("font"), function()
            kit.sheet(function(sheet_width, sheet)
                local rows = kit.col{}
                for _, font in ipairs(Defaults.fonts()) do
                    table.insert(rows, kit.choice(sheet_width, font.name, font.name == Defaults.get("font"), function()
                        sheet:onClose()
                        set("font", font.name)
                    end))
                end
                return rows
            end)
        end),
        stepper("Size", "size"),
        stepper("Line spacing", "line_spacing"),
        stepper("Margins", "margins"),
        kit.item(width, "Alignment", align == "left" and "Left" or "Justified", function()
            set("align", align == "left" and "justify" or "left")
        end),
        kit.item(width, "Bold", bold and "On" or "Off", function() set("bold", not bold) end),
        kit.item(width, "Clear the screen", every == 1 and "Every page" or "Every " .. every .. " pages", function()
            local levels = Defaults.LEVELS.refresh_every
            set("refresh_every", levels[Defaults.level("refresh_every") % #levels + 1])
        end),
        kit.note(width, "For all books. A full redraw removes faint traces of earlier pages, with a short flash."),
    }
end

---------------------------------------------------------------------------
-- Request books in
---------------------------------------------------------------------------

local Languages = kit.Screen:extend{ title = "Request books in" }

local function languagesLine()
    local codes = app.service.requests:languages()
    local first = Requests.languageName(codes[1])
    if #codes == 2 then return first .. " and " .. Requests.languageName(codes[2]) end
    return #codes > 2 and first .. " and " .. #codes - 1 .. " more" or first
end

--- The chosen ones first; the order stays put while the page is open.
function Languages:setup()
    self.codes = { unpack(app.service.requests:languages()) }
    for _, language in ipairs(Requests.LANGUAGES) do
        if not util.arrayContains(self.codes, language[1]) then table.insert(self.codes, language[1]) end
    end
end

function Languages:build(width, height)
    local chosen = app.service.requests:languages()
    return kit.list(self, width, height, self.codes, function(code)
        local at = util.arrayContains(chosen, code)
        return kit.choice(width, Requests.languageName(code), at, function()
            if at and #chosen == 1 then return end
            local codes = { unpack(chosen) }
            if at then table.remove(codes, at) else table.insert(codes, code) end
            app.service.requests:setLanguages(codes)
            self:update()
        end)
    end)
end

---------------------------------------------------------------------------
-- About
---------------------------------------------------------------------------

local About = kit.Screen:extend{ title = "About" }

local CREDITS = {
    "Potato is free software under the GNU Affero General Public License, version 3 (AGPL-3.0). It comes without any warranty. You may share and change it under the same licence.",
    "It is built on KOReader, © the KOReader authors, AGPL-3.0. The BookOrbit sync is derived from the BookOrbit plugin for KOReader, © the BookOrbit contributors, AGPL-3.0. Powered by BookOrbit.",
    "Set in Bitter, © The Bitter Project Authors, and Literata, © The Literata Project Authors. Both are under the SIL Open Font License 1.1.",
}

function About:build(width)
    -- Hidden: holding the version sets the PIN for hooks.lua's escape hatch.
    local version = kit.tap(kit.item(width, "Version", app.updater.label(system.version())), nil, function()
        kit.prompt({ label = "Developer PIN", secret = true, action = "Turn on",
            note = "For debugging. In a book, tap the page, hold Home and enter this PIN." }, function(pin)
                hooks.enableEscape(pin)
                self:update()
            end)
    end)
    local content = kit.col{
        version,
        hooks.escapeEnabled() and kit.item(width, "Developer menu", "On", function()
            hooks.disableEscape()
            self:update()
        end) or kit.v(0),
        kit.item(width, "Source code", "github.com/alkiop/pagepotato"),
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
    if not Device:hasFrontlight() then return "None" end
    if powerd:isFrontlightOff() then return "Off" end
    return math.floor((powerd:frontlightIntensity() - powerd.fl_min) / (powerd.fl_max - powerd.fl_min) * 100 + 0.5) .. "%"
end

local function syncLine()
    if app.syncing then return "syncing" end
    if app.sync_error then return "last sync failed" end
    local at = app.service.store:ns("sync").last_sync_at
    return at and "synced " .. kit.ago(at):gsub("^%u", string.lower) or "not synced yet"
end

--- Who is signed in, and how the sync is doing.
local function accountCard(width)
    local name = (app.service.store:ns("account").name or ""):match("%S.*") or "BookOrbit"
    local size = theme.u(48)
    return kit.card(width, function(inner)
        local avatar = kit.outline(CenterContainer:new{
            dimen = Geom:new{ w = size, h = size },
            kit.text(util.splitToChars(name)[1]:upper(), "book_l", { color = theme.blue }),
        }, { background = theme.blue_tint, thickness = 0, radius = math.floor(size / 2) })
        local forward = kit.icon("forward", theme.u(14))
        local room = inner - size - forward:getSize().w - 2 * theme.gap.m
        return kit.spread(inner, kit.row{ avatar, kit.h("m"), kit.col{
            kit.text(name, "book_m", { width = room }),
            kit.text("BookOrbit, " .. syncLine(), "small", { width = room, color = theme.secondary }),
        } }, forward)
    end)
end

--- Everything on one page: each group is a word over its rows.
function Settings:build(width)
    local timeout = system.getScreenTimeout()
    local queued = app.service.outbox:count()
    local left = Checklist.left()
    local updates = app.updater
    local release = tostring(system.version()):match("%-margin%.(%d+)$")
    local function page(Screen) return function() app:push(Screen:new{}) end end
    local function file(name) return function() push(name) end end
    local content = kit.col{ kit.v("s"), kit.tap(accountCard(width), file("account")) }
    local function group(name, rows)
        table.insert(content, kit.v("m"))
        table.insert(content, kit.text(name, "caption", { color = theme.blue }))
        for _, row in ipairs(rows) do table.insert(content, kit.link(width, row[1], row[2], row[3], theme.u(45))) end
    end
    group("Device", {
        { "Wi-Fi", wifiValue(), file("settings_wifi") },
        { "Light", lightValue(), page(Light) },
        { "Sleep", timeout == math.huge and "Never" or timeout and "After " .. minutesText(timeout) or "Set by the device", page(Sleep) },
        { "Device setup", left > 0 and left .. " to do" or "Done", page(Checklist) },
    })
    group("Reading", {
        { "Text and page", Defaults.get("font"), page(Reading) },
        { "Request books in", languagesLine(), page(Languages) },
    })
    group("Potato", {
        { "Sync", queued > 0 and queued .. " waiting" or kit.ago(app.service.store:ns("sync").last_sync_at), file("settings_sync") },
        { "Storage", require("apps/margin/screens/settings_storage").used(), file("settings_storage") },
        { "Updates", updates:available() and "Available" or updates:state().newest == updates.version and "Up to date" or "Not checked yet", file("settings_updates") },
        { "About", release and "Release " .. release or "Development version", page(About) },
    })
    return content
end

return Settings
