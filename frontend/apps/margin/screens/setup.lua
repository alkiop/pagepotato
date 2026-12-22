--[[-- First run: Wi-Fi, sign in, what Android needs, the first sync. One screen, four steps. ]]

local UIManager = require("ui/uimanager")
local app = require("apps/margin/app")
local kit = require("apps/margin/kit")
local theme = require("apps/margin/theme")
local Checklist = require("apps/margin/screens/checklist")
local Form = require("apps/margin/screens/signin")
local Panel = require("apps/margin/screens/settings_wifi").Panel

local Setup = kit.Screen:extend{ step = 1 }

function Setup:setup()
    -- Interrupted after signing in: carry on from there.
    if app:signedIn() then self.step = 3 end
    self.wifi = Panel.new(self)
    self.form = Form.new(self, function(user)
        self.name = user.name
        app.service.store:ns("setup").pending = true
        app.service.store:save()
        self:update()
    end)
    if self.step == 3 then self.name = app.service.store:ns("account").name end
end

function Setup:onCloseWidget() self.wifi:stop() end

function Setup:onResume()
    if self.step == 1 then self.wifi:scan() end
    self:update()
end

function Setup:go(step)
    self.step, self.page, self.turn = step, 1, nil
    if step > 1 then self.wifi:stop() else self.wifi:scan() end
    self:update("flashui")
    if step == 4 then UIManager:nextTick(function() self:sync() end) end
end

function Setup:onBack()
    if self.step > 1 and self.step < 4 then self:go(self.step - 1) end
    return true
end

local function para(width, text) return kit.para(text, "body", width) end

Setup.steps = {
    { title = "Choose your Wi-Fi", build = function(self, width, height)
        local go = function() self:go(2) end
        local content = self.wifi:build(width, height)
        if not self.wifi:connected() then return content, nil, { "Skip", go } end
        -- Until the list can show, allowing it is the one thing to press.
        if not self.wifi.ready then return content, nil, { "Next", go } end
        return content, { "Next", go }
    end },
    { title = "Sign in to BookOrbit", build = function(self, width)
        if self.name then
            return kit.col{
                kit.text("Signed in as " .. self.name, "book_m", { width = width }), kit.v("m"),
                para(width, "Your books, reading positions and highlights will stay in step with BookOrbit."),
            }, { "Next", function() self:go(3) end },
            { "Change", function()
                self.name = nil
                self:update()
            end }
        end
        return kit.col{
            para(width, "Potato needs both BookOrbit logins: an API key for requests, and the sync login for books and reading positions."),
            kit.v("l"), self.form:build(width), kit.v("m"),
            kit.para("You only do this once. To avoid typing, copy a file to this device and choose Read from file.", "small", width,
                { color = theme.secondary }),
        }, { "Sign in", function() self.form:submit() end },
        { "Read from file", function() self.form:readFile() end }
    end },
    { title = "Set up this device", build = function(self, width)
        local content = kit.col{
            para(width, "Android asks for these once. You can also do them later in Settings, Device setup."), kit.v("l"),
            Checklist.rows(width, function() self:update() end),
        }
        local go = function() self:go(4) end
        if Checklist.left() > 0 then return content, nil, { "Skip the rest", go } end
        return content, { "Next", go }
    end },
    { title = "Getting your library", build = function(self, width)
        if not self.error then
            return kit.col{
                kit.para(self.progress or "Asking BookOrbit for your books", "body", width), kit.v("s"),
                kit.para("This can take a minute. Books themselves are downloaded when you open them.", "small", width,
                    { color = theme.secondary }),
            }
        end
        return para(width, self.error), { "Try again", function()
            self.error = nil
            self:go(4)
        end }, { "Continue without", function() self:finish() end }
    end },
}

function Setup:finish()
    app.service.store:replace("setup", { gestures = app.service.store:ns("setup").gestures })
    app.service.store:save()
    app:go("home")
end

function Setup:say(text)
    self.progress = text
    self:update()
    UIManager:forceRePaint()
end

--- The first sync, in the open: nothing else can be done yet.
function Setup:sync()
    UIManager:forceRePaint()
    local ok, count, err = pcall(function()
        local report, sync_err = app.service.sync:sweep({ manual = true, deliver = false })
        if not report then return nil, sync_err end
        self:say("Getting your book list")
        local n, list_err = app.books:refresh()
        if not n then return nil, list_err end
        self:say(n == 1 and "1 book found" or n .. " books found")
        return n
    end)
    if ok and count then return self:finish() end
    if not ok then require("logger").err("Potato: first sync crashed:", count) end
    self.error = app.explain(ok and err or nil)
    self:update()
end

function Setup:build(width, height)
    local step = self.steps[self.step]
    local head = kit.col{
        kit.v("l"),
        kit.text("Step " .. self.step .. " of " .. #self.steps, "small", { color = theme.secondary }), kit.v("xs"),
        kit.text(step.title, "title"), kit.v("l"),
    }
    local room = height - head:getSize().h - theme.touch - 2 * theme.gap.l
    local content, primary, secondary = step.build(self, width, room)
    local left = self.step > 1 and self.step < 4
        and kit.target(kit.text("Back", "body"), function() self:onBack() end, nil, "left") or kit.h(0)
    local right = kit.row{}
    if secondary then table.insert(right, kit.target(kit.text(secondary[1], "body"), secondary[2], nil, not primary and "right" or nil)) end
    if primary then
        table.insert(right, kit.h("l"))
        table.insert(right, kit.button(primary[1], primary[2]))
    end
    return kit.fill(height - theme.gap.l, kit.col{ head, content }, kit.spread(width, left, right, theme.touch))
end

return Setup
