--[[-- Settings, opened from the menu icon, and its one-page screens. Longer ones have their own files. ]]

local Device = require("device")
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

function Account:setup()
    self.form = require("apps/margin/screens/signin").new(self, function(user)
        kit.ask("Signed in as " .. user.name .. ".", { { "OK" } })
        if user.changed then app:sync("manual") end
    end)
end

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
    local content = kit.col{
        kit.item(width, "Signed in as", account.name or self.form.fields.ko_username),
        self.form:build(width),
        kit.item(width, "Sign out", nil, function() self:signOut() end),
    }
    if self.form.edited then
        table.insert(content, kit.v("l"))
        table.insert(content, kit.button("Check and save", function() self.form:submit() end))
    end
    return content
end

---------------------------------------------------------------------------
-- Reading
---------------------------------------------------------------------------

local Reading = kit.Screen:extend{ title = "Reading" }

function Reading:build(width)
    local function set(key, value)
        Defaults.set(key, value)
        self:update()
    end
    local function stepper(label, key)
        local levels, at = Defaults.LEVELS[key], Defaults.level(key)
        local function side(text, to)
            return kit.target(kit.text(text, "body", { color = levels[to] and theme.black or theme.border }),
                function() if levels[to] then set(key, levels[to]) end end)
        end
        return kit.item(width, label, kit.row{
            side("\u{2212}", at - 1), kit.text(at .. " of " .. #levels, "body", { color = theme.secondary }), side("+", at + 1),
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
        kit.item(width, "Bold text", bold and "On" or "Off", function() set("bold", not bold) end),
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

local function languageNames()
    local names = {}
    for i, code in ipairs(app.service.requests:languages()) do names[i] = Requests.languageName(code) end
    return table.concat(names, ", ")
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
            note = "For debugging. In a book, tap the page, hold Back and enter this PIN." }, function(pin)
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
        kit.item(width, "Wi-Fi", wifiValue(), file("settings_wifi")),
        kit.item(width, "Light", lightValue(), page(Light)),
        kit.item(width, "Sleep and power", timeout and timeout .. " min", page(Sleep)),
        kit.item(width, "Reading", Defaults.get("font"), page(Reading)),
        kit.item(width, "Request books in", languageNames(), page(Languages)),
        kit.item(width, "Sync", kit.ago(app.service.store:ns("sync").last_sync_at), file("settings_sync")),
        kit.item(width, "Storage", free and util.getFriendlySize(free) .. " free", file("settings_storage")),
        kit.item(width, "Updates", app.updater:available() and "Available" or nil, file("settings_updates")),
        kit.item(width, "Device setup", Checklist.left() > 0 and Checklist.left() .. " to do" or nil, page(Checklist)),
        kit.item(width, "Account", account.name, page(Account)),
        kit.item(width, "About", nil, page(About)),
    }
end

return Settings
