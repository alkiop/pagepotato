--[[-- The BookOrbit sign-in form: a screen for Settings, and a setup step. ]]

local DataStorage = require("datastorage")
local Device = require("device")
local Account = require("apps/margin/account")
local app = require("apps/margin/app")
local kit = require("apps/margin/kit")
local system = require("apps/margin/system")

local FIELDS = {
    { "server", "Server address", hint = "books.example.com",
        note = "The address you open BookOrbit with." },
    { "api_key", "API key", hint = "bok_", lines = 2,
        note = "In BookOrbit, open your account settings and make an API key. It lets you search for and request books." },
    { "ko_username", "Sync username",
        note = "The login another e-reader uses to sync with BookOrbit. It is separate from your BookOrbit account." },
    { "ko_password", "Sync password", secret = true, note = "The password that goes with the sync username." },
}

local Form = {}
Form.__index = Form

--- on_done(user) runs after a successful sign-in; user = { name, changed }.
function Form.new(screen, on_done)
    local creds = app.service.config:credentials()
    return setmetatable({ screen = screen, on_done = on_done, fields = {
        server = creds.server_url and creds.server_url:gsub("/api/v1$", "") or nil,
        api_key = creds.api_key, ko_username = creds.ko_user, ko_userkey = creds.ko_key,
    } }, Form)
end

function Form:value(name)
    local value = self.fields[name]
    if name == "api_key" and value then return "bok_…" .. value:sub(-4) end
    if name == "ko_password" then return value and "Entered" or self.fields.ko_userkey and "Unchanged" or nil end
    return value
end

--- Opens one field; the button leads through the ones still empty.
function Form:edit(index)
    local field = FIELDS[index]
    local name = field[1]
    local following
    for i = index + 1, #FIELDS do
        if not self:value(FIELDS[i][1]) then
            following = i
            break
        end
    end
    local function keep(text)
        self.fields[name] = text ~= "" and text or nil
        if self.error and self.error.field == name then self.error = nil end
        self.screen:update()
    end
    kit.prompt({
        label = field[2], hint = field.hint, note = field.note, secret = field.secret, lines = field.lines,
        text = self.fields[name], action = following and "Next" or "Done", on_leave = keep,
    }, function(text)
        keep(text)
        if following then self:edit(following) end
    end)
end

--- Returns true when signed in; otherwise the form says what is wrong.
function Form:submit()
    local user, err = app:busy("Checking your sign-in", function() return Account.signIn(app.service, self.fields) end)
    self.error = not user and (err.message and err or { message = app.explain(err) }) or nil
    self.screen:update()
    if not user then return end
    if user.changed then app.books:clear() end
    self.on_done(user)
    return true
end

function Form:readFile()
    if not system.permissions.has("storage") and system.is_android then
        return kit.ask("To read the file, Android needs your permission once.",
            { { "Cancel" }, { "Allow", function() system.permissions.request("storage") end } })
    end
    local fs = app.service.ctx.fs
    local path = (Device.home_dir or DataStorage:getFullDataDir()) .. "/potato.txt"
    local text = fs:read(path)
    local fields = text and Account.parseFile(text)
    if not fields then
        return kit.ask((text and "potato.txt has none of the lines Potato looks for." or "There is no potato.txt on this device yet.")
            .. " On a computer, make a text file with this name and these four lines, copy it to the top folder of this device, then try again."
            .. "\n\nserver=books.example.com\nkey=bok_…\nusername=your sync username\npassword=your sync password",
            { { "Cancel" }, { "Try again", function() self:readFile() end } })
    end
    for name, value in pairs(fields) do self.fields[name] = value end
    if self:submit() and not fs:remove(path) then
        kit.ask("You're signed in, but potato.txt couldn't be deleted. Delete it yourself: it holds your password.", { { "OK" } })
    end
end

function Form:build(width)
    local content = kit.col{}
    for i, field in ipairs(FIELDS) do
        table.insert(content, kit.item(width, field[2], self:value(field[1]) or "Enter", function() self:edit(i) end))
        if self.error and self.error.field == field[1] then
            table.insert(content, kit.v("m"))
            table.insert(content, kit.para(self.error.message, "body", width))
            table.insert(content, kit.v("m"))
        end
    end
    if self.error and not self.error.field then
        table.insert(content, kit.v("m"))
        table.insert(content, kit.para(self.error.message, "body", width))
    end
    return content
end

local SignIn = kit.Screen:extend{ title = "Change sign-in" }
SignIn.Form = Form

function SignIn:setup()
    self.form = Form.new(self, function(user)
        app:back()
        kit.ask("Signed in as " .. user.name .. ".", { { "OK" } })
        if user.changed then app:sync("manual") end
    end)
end

function SignIn:build(width)
    return kit.col{
        self.form:build(width), kit.v("l"),
        kit.row{
            kit.button("Sign in", function() self.form:submit() end), kit.h("l"),
            kit.target(kit.text("Read from file", "body"), function() self.form:readFile() end),
        },
    }
end

return SignIn
