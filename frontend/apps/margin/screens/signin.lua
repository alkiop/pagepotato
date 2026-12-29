--[[--
Signing in to BookOrbit: with a username and password, an API key, or a file.
The same pages serve the first run and the account page: app:push(SignIn:new{}).
]]

local CenterContainer = require("ui/widget/container/centercontainer")
local DataStorage = require("datastorage")
local Device = require("device")
local Geom = require("ui/geometry")
local NetworkMgr = require("ui/network/manager")
local Account = require("apps/margin/account")
local app = require("apps/margin/app")
local ffiutil = require("ffi/util")
local kit = require("apps/margin/kit")
local system = require("apps/margin/system")
local theme = require("apps/margin/theme")
local time = require("ui/time")
local util = require("util")

local SERVER = { "server", "BookOrbit address", hint = "books.example.com", note = "The address you open BookOrbit with.",
    keys = { "-", "/", ":" } }

local function withKey(service, fields, sync_password)
    fields.sync_password = sync_password
    return Account.signIn(service, fields)
end

local WAYS = {
    password = {
        title = "Where are your books?", lead = "Sign in the way you do on your phone or computer.",
        submit = Account.login, SERVER, { "username", "Username" }, { "password", "Password", secret = true },
    },
    key = {
        title = "Use an API key",
        lead = "In BookOrbit on the web, open your account settings and make a key with Read and write access, KOReader sync and book requests.",
        submit = withKey, SERVER, { "api_key", "API key", hint = "bok_", lines = 2, keys = { "_", "-" } },
    },
}

local SignIn = kit.Screen:extend{ signs_in = true }

---------------------------------------------------------------------------
-- Shared by these pages and the setup
---------------------------------------------------------------------------

local function centred(width, widget)
    return CenterContainer:new{ dimen = Geom:new{ w = width, h = widget:getSize().h }, widget }
end

--- The primary button over a quiet one, centred at the foot of a page. Each is { label, fn }.
function SignIn.actions(width, primary, secondary)
    return kit.col{
        centred(width, kit.button(primary[1], primary[2], theme.u(245))), kit.v("s"),
        secondary and centred(width, kit.target(kit.text(secondary[1], "body", { color = theme.blue }), secondary[2]))
            or kit.v(theme.touch),
        kit.v("l"),
    }
end

--- One picture, one thing to say. opts: art, title, text, note, primary, secondary.
function SignIn.poster(width, height, opts)
    local text_w = math.floor(width * 0.85)
    local content = kit.col{
        kit.v("xl"), centred(width, kit.icon(opts.art, theme.u(255))), kit.v("l"),
        centred(width, kit.para(opts.title, "display", text_w, { align = "center", leading = 0.1 })), kit.v("m"),
        centred(width, kit.para(opts.text, "prose", text_w, { align = "center" })),
    }
    if opts.note then
        table.insert(content, kit.v("m"))
        table.insert(content, centred(width, kit.para(opts.note, "small", text_w, { align = "center", color = theme.secondary })))
    end
    return kit.fill(height, content, SignIn.actions(width, opts.primary, opts.secondary))
end

--- Opens the Wi-Fi page; `retry` runs on coming back from it with a connection.
function SignIn.chooseWifi(retry)
    app:push(require("apps/margin/screens/settings_wifi"):new{ onBack = function()
        app:back()
        if NetworkMgr:isConnected() then retry() end
        return true
    end })
end

--- Asks for the one thing that is missing, then calls retry(sync_password). False when it is something else.
local function help(err, retry, sync_password)
    if err.reason == "offline" then
        kit.ask(err.message, { { "Cancel" }, { "Choose Wi-Fi", function()
            SignIn.chooseWifi(function() retry(sync_password) end)
        end } })
    elseif err.reason == "need_sync_password" then
        kit.prompt({ label = "Sync password", note = err.message, secret = true, action = "Sign in" }, retry)
    else
        return false
    end
    return true
end

--- Leaves the sign-in pages once somebody is signed in.
local function finish(user)
    app.service.store:ns("account").username = user.username
    app.service.store:save()
    if user.changed then app.books:clear() end
    if not app.stack[1].tab then -- the first run: its library page is next
        app.service.store:ns("setup").pending = true
        app.service.store:save()
        return app:go("setup")
    end
    -- Someone else's book doesn't stay open.
    if user.changed and app.reading then app:go("home") end
    while app.stack[#app.stack].signs_in do app:back() end
    app:sync("manual")
end

---------------------------------------------------------------------------
-- By hand
---------------------------------------------------------------------------

function SignIn:setup()
    self.way = "password"
    local account = app.service.store:ns("account")
    self.fields = self.fields or {
        server = app.service.store:ns("setup").server or account.server and account.server:gsub("/api/v1$", ""),
        username = account.username,
    }
    self.title = WAYS.password.title
end

function SignIn:use(way)
    self.way, self.title, self.error = way, WAYS[way].title, nil
    self:update("flashui")
end

function SignIn:onBack()
    if self.way == "key" then self:use("password") return true end
    return kit.Screen.onBack(self)
end

--- The first field still to fill in, leaving out the one at `except`.
function SignIn:empty(except)
    for i, field in ipairs(WAYS[self.way]) do
        if i ~= except and not self.fields[field[1]] then return i end
    end
end

--- Opens one field; its button leads through the ones still empty, then signs in.
function SignIn:edit(index)
    local field = WAYS[self.way][index]
    local name = field[1]
    local function keep(text)
        self.fields[name] = text ~= "" and text or nil
        if name == "server" then
            app.service.store:ns("setup").server = self.fields.server
            app.service.store:save()
        end
        if self.error and self.error.field == name then self.error = nil end
        self:update()
    end
    kit.prompt({
        label = field[2], hint = field.hint, note = field.note, secret = field.secret, lines = field.lines, keys = field.keys,
        text = self.fields[name], action = self:empty(index) and "Next" or "Sign in", on_leave = keep,
    }, function(text)
        keep(text)
        self:next()
    end)
end

function SignIn:next()
    local empty = self:empty()
    if empty then self:edit(empty) else self:submit() end
end

function SignIn:submit(sync_password)
    self.error = nil
    self:update()
    local user, err = app:busy("Signing in", function()
        local asked = time.now()
        local user, err = WAYS[self.way].submit(app.service, self.fields, sync_password)
        -- An instant "no" would leave the page looking untouched on a second try.
        if not user then ffiutil.usleep(math.max(0, 700000 - time.to_us(time.now() - asked))) end
        return user, err
    end)
    if user then return finish(user) end
    err.message = err.message or app.explain(err)
    if help(err, function(sync) self:submit(sync) end, sync_password) then return end
    local reason = err.reason
    if reason == "password_login_off" or reason == "keys_not_allowed" or reason == "key_limit" then
        return self:offer(err.message, reason == "keys_not_allowed")
    end
    self.error = err
    self:update()
end

--- The two ways in for an account that has no password, or can't use it here.
function SignIn:offer(message, no_keys)
    kit.ask(message, {
        no_keys and { "Cancel" } or { "Use an API key", function() self:use("key") end },
        { "Use a sign-in file", function() app:push(self.File:new{}) end },
    })
end

function SignIn:build(width)
    local way = WAYS[self.way]
    local content = kit.col{ kit.para(way.lead, "body", width, { color = theme.secondary }), kit.v("l") }
    for i, field in ipairs(way) do
        local value = self.fields[field[1]]
        local wrong = self.error and self.error.field == field[1]
        if value and field.secret then value = ("•"):rep(#util.splitToChars(value)) end
        if value and field[1] == "api_key" and #value > 12 then value = value:sub(1, 4) .. "…" .. value:sub(-4) end
        table.insert(content, kit.tap(kit.col{
            kit.text(field[2], "small", { color = theme.secondary }),
            kit.spread(width, kit.text(value or field.hint or "", "body", { width = width, color = not value and theme.border or nil }),
                kit.h(0), theme.u(38)),
            kit.rule(width, theme.black, wrong and theme.u(2) or theme.u(1)),
        }, function() self:edit(i) end))
        if wrong then
            table.insert(content, kit.v("s"))
            table.insert(content, kit.para(self.error.message, "body", width))
        end
        table.insert(content, kit.v("m"))
    end
    if self.error and not self.error.field then
        table.insert(content, kit.para(self.error.message, "body", width))
        table.insert(content, kit.v("m"))
    end
    table.insert(content, kit.spread(width, self.way == "password"
        and kit.target(kit.text("No password?", "body", { color = theme.blue }), function()
            self:offer("If you sign in to BookOrbit without a password, use a sign-in file or an API key here.")
        end, nil, "left") or kit.h(0), kit.button("Sign in", function() self:next() end), theme.touch))
    return content
end

---------------------------------------------------------------------------
-- From a file
---------------------------------------------------------------------------

local File = kit.Screen:extend{ title = "", signs_in = true }
SignIn.File = File

function File.find()
    local top = Device.home_dir or DataStorage:getFullDataDir()
    return Account.findFile(app.service.ctx.fs, { top, top .. "/Download" })
end

function File:setup() if not self.found then self:look() end end

function File:look()
    self.allowed = system.permissions.has("storage")
    if self.allowed then self.found, self.reason = File.find() end
end

function File:onResume()
    if not self.found then self:look() end
    self:update()
    return kit.Screen.onResume(self)
end

--- Goes to the sign-in form, with what is known already filled in.
function File:typeIn(fields)
    app:back()
    local form = app.stack[#app.stack]
    if not form.signs_in then
        form = SignIn:new{}
        app:push(form)
    end
    for name, value in pairs(fields or {}) do form.fields[name] = value end
    form:update()
end

function File:submit(sync_password)
    local found, fs = self.found, app.service.ctx.fs
    found.fields.sync_password = sync_password
    local user, err = app:busy("Signing in", function() return Account.useFile(app.service, found) end)
    if not user then
        err.message = err.message or app.explain(err)
        if help(err, function(sync) self:submit(sync) end, sync_password) then return end
        return kit.ask(err.message, { { "Cancel" }, { "Type it in", function() self:typeIn({ server = found.fields.server }) end } })
    end
    finish(user)
    if found.kind == "zip" then
        return kit.ask("You're signed in. Delete the sign-in file from this device? Keep it if you still need it for another one.", {
            { "Keep" }, { "Delete", function()
                if not fs:remove(found.path) then kit.ask("The file couldn't be deleted. Delete it from a computer.", { { "OK" } }) end
            end },
        })
    end
    if not fs:remove(found.path) then
        kit.ask("You're signed in, but potato.txt couldn't be deleted. Delete it yourself: it holds your sign-in.", { { "OK" } })
    end
end

function File:build(width, height)
    local by_hand = { "Type it in instead", function() self:typeIn() end }
    if self.found then
        local fields = self.found.fields
        return SignIn.poster(width, height, {
            art = "sign-in-file", title = "Found your sign-in file",
            text = "It's for " .. (fields.server or ""):gsub("^%a+://", ""):gsub("/+$", "")
                .. (fields.ko_username and ", signing in as " .. fields.ko_username or "") .. ".\nNothing to type.",
            note = self.found.kind == "txt" and "Potato deletes the file once you're signed in." or nil,
            primary = { "Sign in", function() self:submit() end }, secondary = by_hand,
        })
    end
    if not self.allowed then
        return SignIn.poster(width, height, {
            art = "potato-reading", title = "May I look for it?",
            text = "Android asks once before Potato can see the files on this device. Your books are kept there too.",
            primary = { "Allow", function()
                local ok, err = system.permissions.request("storage")
                if not ok then return kit.ask(err, { { "OK" } }) end
                self:look()
                self:update()
            end }, secondary = by_hand,
        })
    end
    return SignIn.poster(width, height, {
        art = "potato-reading", title = self.reason == "unreadable" and "I can't read this one" or "No file here yet",
        text = self.reason == "unreadable"
            and "There is a sign-in file, but nothing in it that Potato can use. Download it from BookOrbit again, or check the two lines in potato.txt: server= and key=."
            or "Download the KOReader plugin zip from BookOrbit, or make a text file named potato.txt with the lines server= and key=. Connect this device to a computer with a USB cable and copy the file to its top folder.",
        primary = { "Look again", function()
            self:look()
            self:update("flashui")
        end }, secondary = by_hand,
    })
end

return SignIn
