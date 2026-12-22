--[[-- What Potato can't do by itself on this device, once. Opened from Settings and from Home's card. ]]

local app = require("apps/margin/app")
local kit = require("apps/margin/kit")
local system = require("apps/margin/system")
local theme = require("apps/margin/theme")

local Checklist = kit.Screen:extend{ title = "Device setup" }

local function permission(kind)
    return function() return system.permissions.has(kind) end, function() return system.permissions.request(kind) end
end

local function done() return app.service.store:ns("setup") end

local STEPS = {
    { "Use Potato as the home screen", "The Home button then always brings you here.",
        system.isDefaultHome, system.requestHome },
    { "Allow access to files", "Your books are stored on this device.", permission("storage") },
    { "Allow changing the sleep time", "Settings, Sleep and power uses it.", permission("write_settings") },
    { "Allow installing updates", "Only for new versions of Potato, and only when you say so.", permission("install") },
    -- Nothing tells an app whether this one is done, so the reader does.
    { "Turn off gestures and the navigation ball", "In the device settings, so a swipe always turns the page.",
        function() return done().gestures == true end,
        function(update)
            kit.ask("In the device settings, turn off side gestures and the navigation ball. Then come back with the Home button.", {
                { "It's off", function()
                    done().gestures = true
                    app.service.store:save()
                    update()
                end },
                { "Open settings", function() system.openSettings("main") end },
            })
            return true
        end },
}

--- How many steps are left.
function Checklist.left()
    local left = 0
    for _, step in ipairs(STEPS) do
        if not step[3]() then left = left + 1 end
    end
    return left
end

function Checklist:build(width, height)
    if Checklist.left() == 0 then
        return kit.empty(width, height, "Nothing left to peel.", { note = "This device is set up. Everything else is in Settings." })
    end
    local function update() self:update() end
    local content = kit.col{ kit.para("Android and Boox want these done by hand, once.", "body", width, { color = theme.secondary }), kit.v("m") }
    for _, step in ipairs(STEPS) do
        local is_done = step[3]()
        local right = is_done and kit.icon("check") or kit.text("Set up", "body", { color = theme.blue })
        local text_w = width - right:getSize().w - theme.gap.m
        local label = kit.col{
            kit.para(step[1], "body", text_w), kit.para(step[2], "small", text_w, { color = theme.secondary }),
        }
        table.insert(content, kit.item(width, label, right, not is_done and function()
            local ok, err = step[4](update)
            if not ok then return kit.ask(err, { { "OK" } }) end
            update()
        end or nil))
    end
    return content
end

function Checklist:onResume()
    self:update()
    return kit.Screen.onResume(self)
end

return Checklist
