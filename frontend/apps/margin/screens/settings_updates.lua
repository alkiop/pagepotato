local app = require("apps/margin/app")
local kit = require("apps/margin/kit")
local system = require("apps/margin/system")
local theme = require("apps/margin/theme")
local util = require("util")

local Updates = kit.Screen:extend{ title = "Updates" }


function Updates:check()
    local _, err = app:busy("Checking for updates", function() return app.updater:check() end)
    self.checked = not err
    self:update()
    if err then kit.ask(type(err) == "string" and err or app.explain(err), { { "OK" } }) end
end

function Updates:install(found)
    if not system.permissions.has("install") then
        return kit.ask("Android needs your permission once before Potato can install updates.", {
            { "Cancel" }, { "Allow", function() system.permissions.request("install") end },
        })
    end
    local path, err = app:busy("Downloading update", function(set)
        local last = os.time()
        return app.updater:download(found, function(got, total)
            if os.time() > last then
                last = os.time()
                set(string.format("Downloading update, %d%%", math.floor(got / total * 100)))
            end
        end)
    end)
    local ok
    if path then ok, err = system.installApk(path) end
    if not ok then kit.ask(type(err) == "string" and err or app.explain(err), { { "OK" } }) end
end

function Updates:build(width, height)
    local updater = app.updater
    local found = updater:available()
    local content = kit.col{
        kit.item(width, "This version", updater.label(updater.version)),
        kit.item(width, "Last checked", kit.ago(updater:state().checked_at)),
        kit.v("l"),
    }
    if not found then
        if self.checked then
            table.insert(content, kit.para("This is the newest version.", "body", width))
            table.insert(content, kit.v("l"))
        end
        table.insert(content, kit.button("Check now", function() self:check() end))
        table.insert(content, kit.note(width, "Potato looks for updates once a day on Wi-Fi. It never installs one without asking."))
        return content
    end
    table.insert(content, kit.text("Version " .. updater.label(found.version) .. " is available", "strong"))
    table.insert(content, kit.v("m"))
    table.insert(content, kit.row{
        kit.button("Install" .. (found.size and ", " .. util.getFriendlySize(found.size) or ""), function() self:install(found) end),
        kit.h("l"), kit.target(kit.text("Check again", "body"), function() self:check() end),
    })
    table.insert(content, kit.v("l"))
    if found.notes ~= "" then
        local line = kit.para("X", "prose", width):getSize().h
        local room = height - content:getSize().h - theme.gap.l
        return kit.col{ content, kit.para(found.notes, "prose", width, { lines = math.max(3, math.floor(room / line)) }) }
    end
    return content
end

return Updates
