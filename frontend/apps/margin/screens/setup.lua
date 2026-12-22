--[[-- First run: Welcome, and after signing in (signin.lua), the library arriving. ]]

local NetworkMgr = require("ui/network/manager")
local UIManager = require("ui/uimanager")
local app = require("apps/margin/app")
local kit = require("apps/margin/kit")
local system = require("apps/margin/system")
local theme = require("apps/margin/theme")
local SignIn = require("apps/margin/screens/signin")

local Setup = kit.Screen:extend{}

function Setup:setup()
    -- Signed in means the first sync is still to do, now or after an interruption.
    self.ready = app:signedIn()
    UIManager:nextTick(function() if self.ready then self:sync() else self:look() end end)
end

--- Offers a sign-in file that is already there, once per file. Never asks for permission.
function Setup:look()
    if self.ready or app.stack[#app.stack] ~= self or not system.permissions.has("storage") then return end
    local found = SignIn.File.find()
    if not found or found.path == self.offered then return end
    self.offered = found.path
    app:push(SignIn.File:new{ found = found })
end

function Setup:onResume()
    kit.Screen.onResume(self)
    self:look()
end

function Setup:finish()
    app.service.store:ns("setup").pending = nil
    app.service.store:save()
    app.sync_error = self.error -- so Home says it isn't synced
    app:go("home")
end

--- The first sync, in the open: nothing else can be done yet.
function Setup:sync()
    self.count, self.error = nil, nil
    self:update()
    UIManager:forceRePaint()
    local ok, count, err = pcall(function()
        local report, sync_err = app.service.sync:sweep({ manual = true, deliver = false })
        if not report then return nil, sync_err end
        return app.books:refresh()
    end)
    if not ok then require("logger").err("Potato: first sync crashed:", count) end
    self.count = ok and count or nil
    if not self.count then self.error = ok and err or { kind = "internal" } end
    self:update("flashui")
end

local COLUMNS, ROWS = 4, 2

function Setup:covers(width)
    local gap = theme.gap.l
    local w = math.floor((width - (COLUMNS - 1) * gap) / COLUMNS)
    local shown = {}
    for i, book in ipairs(app.books:list{ sort = "added" }) do
        if i > COLUMNS * ROWS then break end
        shown[i] = book
    end
    app.books:fetchCovers(shown, function() self:update() end)
    local grid = kit.col{}
    for i = 1, #shown, COLUMNS do
        local row = kit.row{}
        for j = i, math.min(#shown, i + COLUMNS - 1) do
            if j > i then table.insert(row, kit.h(gap)) end
            table.insert(row, kit.cover(shown[j], app.books:coverPath(shown[j]), w, math.floor(w * 1.5)))
        end
        if i > 1 then table.insert(grid, kit.v(gap)) end
        table.insert(grid, row)
    end
    return grid
end

function Setup:build(width, height)
    if not self.ready then
        return SignIn.poster(width, height, {
            art = "potato-reading", title = "Hi, I'm Potato.",
            text = "Let's get your BookOrbit library\nonto this screen.",
            primary = { "Sign in", function() app:push(SignIn:new{}) end },
            secondary = { "I have a sign-in file", function() app:push(SignIn.File:new{}) end },
        })
    end
    local name = (app.service.store:ns("account").name or ""):match("^%S+")
    local greeting = name and "Welcome, " .. name .. "." or "Welcome."
    local head = kit.col{ kit.v("m"), kit.text(greeting, "display", { width = width }), kit.v("m") }
    local function page(text, body, primary, secondary)
        return kit.fill(height, kit.col{ head, kit.para(text, "prose", width), kit.v("l"), body or kit.v(0) },
            primary and SignIn.actions(width, primary, secondary) or kit.v(0))
    end
    if self.error then
        local function retry() self:sync() end
        return page("You're signed in, but your books haven't arrived. " .. app.explain(self.error), nil,
            NetworkMgr:isConnected() and { "Try again", retry } or { "Choose Wi-Fi", function() SignIn.chooseWifi(retry) end },
            { "Continue without", function() self:finish() end })
    end
    if not self.count then return page("Fetching your books. This can take a minute.") end
    if self.count == 0 then
        return SignIn.poster(width, height, {
            art = "potato-reading", title = greeting,
            text = "You're signed in, but your library is empty. Books you add in BookOrbit show up here after a sync.",
            primary = { "Continue", function() self:finish() end },
        })
    end
    return page("Here's your library. " .. (self.count == 1 and "One book, right where you left it."
        or self.count .. " books, right where you left them."), kit.col{
            self:covers(width), kit.v("l"),
            kit.row{ kit.icon("check"), kit.h("s"), kit.text("Books download when you open them.", "body") },
        }, { "Start reading", function() self:finish() end })
end

return Setup
