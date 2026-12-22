--[[-- Wi-Fi: the settings screen, and the same panel for the first setup step. ]]

local NetworkMgr = require("ui/network/manager")
local UIManager = require("ui/uimanager")
local kit = require("apps/margin/kit")
local system = require("apps/margin/system")
local theme = require("apps/margin/theme")

local POLL = 3 -- seconds between looks at the scan results
local CONNECT_TRIES = 20 -- seconds a network gets to become the current one

local Panel = {}
Panel.__index = Panel

function Panel.new(screen)
    local self = setmetatable({ screen = screen }, Panel)
    self.poll = function() self:look() end
    self:scan()
    return self
end

function Panel:stop()
    UIManager:unschedule(self.poll)
    if self.watch then UIManager:unschedule(self.watch) end
end

--- The names and strengths can only be read with location allowed and turned on.
local function locationReady()
    return system.permissions.has("location") and system.locationEnabled()
end

function Panel:scan()
    UIManager:unschedule(self.poll)
    if system.wifi.isEnabled() and locationReady() then system.wifi.startScan() end -- refused when repeated too soon: old results do
    self:read()
    UIManager:scheduleIn(POLL, self.poll)
end

--- Reads the current state; true when something visible changed.
function Panel:read()
    self.on = system.wifi.isEnabled()
    self.ready = locationReady()
    self.networks = self.on and self.ready and system.wifi.scanResults() or {}
    -- The one in use first, then by strength as system.wifi returns them.
    for i, network in ipairs(self.networks) do
        if network.connected then
            table.insert(self.networks, 1, table.remove(self.networks, i))
            break
        end
    end
    local seen = { tostring(self.on), tostring(self.ready), tostring(NetworkMgr:isConnected()) }
    for _, n in ipairs(self.networks) do table.insert(seen, n.ssid .. n.level .. tostring(n.connected) .. tostring(n.saved)) end
    local before = self.seen
    self.seen = table.concat(seen, "\n")
    return self.seen ~= before
end

function Panel:look()
    if self:read() and UIManager:getTopmostVisibleWidget() == self.screen then self.screen:update() end
    UIManager:scheduleIn(POLL, self.poll)
end

--- What the system said, and the way around it when it refuses for good.
local function refused(err, retry)
    kit.ask(err, {
        { "Open device settings", function() system.openSettings("main") end },
        retry and { "Try again", retry } or { "OK" },
    })
end

function Panel:toggle()
    local ok, err = system.wifi.setEnabled(not self.on)
    if not ok then return refused(err) end
    self:scan()
    self.screen:update()
end

function Panel:connected()
    return NetworkMgr:isConnected() and system.wifi.isEnabled()
end

function Panel:connect(network, password)
    local ok, err = system.wifi.connect(network.ssid, password)
    if not ok then return refused(err, function() self:choose(network) end) end
    self.connecting = network.ssid
    self.screen:update()
    local tries = 0
    self.watch = function()
        tries = tries + 1
        local current = system.wifi.current()
        if current and current.ssid == network.ssid then
            self.connecting = nil
            self:read()
            return self.screen:update()
        end
        if tries < CONNECT_TRIES then return UIManager:scheduleIn(1, self.watch) end
        self.connecting = nil
        -- Android never says that a password was wrong, and would keep retrying it.
        if password then system.wifi.forget(network.ssid) end
        self:read()
        self.screen:update()
        kit.ask("Couldn't connect to " .. network.ssid .. ". " .. (network.secured
            and "Check the password, then try again." or "Move closer to it, then try again."),
            { { "Cancel" }, { "Try again", function() self:choose(network) end } })
    end
    UIManager:scheduleIn(1, self.watch)
end

function Panel:choose(network)
    if self.connecting then return end
    local function forget()
        local ok, err = system.wifi.forget(network.ssid)
        if not ok then kit.ask(err, { { "OK" } }) end
        self:read()
        self.screen:update()
    end
    if network.connected then
        if network.saved then
            return kit.ask("Connected to " .. network.ssid .. ".", { { "Forget", forget }, { "Close" } })
        end
        return kit.ask("Connected to " .. network.ssid .. ". This network was added in the device settings, so it can only be forgotten there.",
            { { "Close" } })
    end
    if network.saved then
        return kit.ask(network.ssid, { { "Forget", forget }, { "Connect", function() self:connect(network) end } })
    end
    if not network.secured then return self:connect(network) end
    kit.prompt({ label = "Password for " .. network.ssid, secret = true, action = "Connect" },
        function(password) self:connect(network, password) end)
end

--- Four bars, as many black as the signal is strong (level 0-4).
local function bars(level)
    local row = kit.row{ align = "bottom" }
    for i = 1, 4 do
        if i > 1 then table.insert(row, kit.h(theme.u(2))) end
        table.insert(row, kit.rule(theme.u(3), i <= level and theme.black or theme.rule, theme.u(4) * i))
    end
    return row
end

function Panel:row(width, network)
    local status = ""
    if self.connecting == network.ssid then status = "Connecting"
    elseif network.connected then status = "Connected"
    elseif network.saved then status = "Saved"
    elseif not network.secured then status = "Open" end
    local right = kit.row{ kit.text(status, "small", { color = theme.secondary }), kit.h("m"), bars(network.level) }
    local label = kit.text(network.ssid, network.connected and "strong" or "body",
        { width = width - right:getSize().w - theme.gap.m })
    return kit.item(width, label, right, function() self:choose(network) end)
end

function Panel:build(width, height)
    local content = kit.col{
        kit.item(width, "Wi-Fi", self.on and "On" or "Off", function() self:toggle() end),
    }
    if not self.on then
        table.insert(content, kit.note(width, "Books on this device still open. Syncing and downloads wait until Wi-Fi is on."))
        return content
    end
    if not self.ready then
        table.insert(content, kit.v("m"))
        table.insert(content, kit.para("Android only lists nearby networks while location is on. Potato doesn't use or store your location.",
            "body", width))
        table.insert(content, kit.v("l"))
        local allowed = system.permissions.has("location")
        table.insert(content, kit.button(allowed and "Turn on location" or "Allow location", function()
            local ok, err
            if allowed then ok, err = system.openSettings("location")
            else ok, err = system.permissions.request("location") end
            if not ok then return refused(err) end
            self:scan()
            self.screen:update()
        end))
        return content
    end
    if #self.networks == 0 then
        table.insert(content, kit.note(width, "Looking for networks"))
        return content
    end
    table.insert(content, kit.v("l"))
    table.insert(content, kit.text("Networks", "strong"))
    table.insert(content, kit.v("s"))
    return kit.col{ content, kit.list(self.screen, width, height - content:getSize().h, self.networks,
        function(network) return self:row(width, network) end) }
end

local Wifi = kit.Screen:extend{ title = "Wi-Fi" }
Wifi.Panel = Panel

function Wifi:setup() self.panel = Panel.new(self) end
function Wifi:build(width, height) return self.panel:build(width, height) end
function Wifi:onCloseWidget() self.panel:stop() end
function Wifi:onResume()
    self.panel:scan()
    self:update()
    return kit.Screen.onResume(self)
end

return Wifi
