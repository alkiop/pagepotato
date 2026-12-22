--[[-- The copies BookOrbit found for a request, for people who may choose one. ]]

local Handle = require("apps/margin/screens/handle")
local Service = require("apps/margin/bookorbit/requests")
local app = require("apps/margin/app")
local kit = require("apps/margin/kit")
local theme = require("apps/margin/theme")

local Copies = kit.Screen:extend{ page = 1 }

-- item: the request. done(item): the request after a copy was chosen, or nothing when it changed meanwhile.

--- Opens the page once BookOrbit has asked its sources.
function Copies.open(item, done)
    local found = Copies.search(item, item.title, done)
    if found then app:push(Copies:new{ title = item.title, item = item, query = item.title, found = found, done = done }) end
end

function Copies.search(item, query, done)
    local found, err = app:busy("Looking for copies of " .. query .. ". This can take a minute.", function()
        return app.service.requests:copies(item, query)
    end)
    if not found then return Handle.finish(nil, err, done) end
    return found
end

function Copies:again()
    kit.prompt({ hint = "Title", text = self.query, action = "Search" }, function(query)
        local found = Copies.search(self.item, query, self.done)
        if not found then return end
        self.query, self.found, self.page = query, found, 1
        self:update()
    end)
end

function Copies:build(width, height)
    local copies, silent = self.found.releases, 0
    for _, source in ipairs(self.found.indexers) do
        if not source.ok then silent = silent + 1 end
    end
    local head = kit.section(width, #copies == 0 and "No copies" or #copies == 1 and "1 copy" or #copies .. " copies", "Search again", function() self:again() end)
    if #copies == 0 then
        return kit.col{ head, kit.empty(width, height - head:getSize().h, "Nothing to choose from.", { note = #self.found.indexers == 0 and "BookOrbit has no sources to look in. An administrator can add them there."
            or silent == #self.found.indexers and "None of BookOrbit's sources answered. Try again in a few minutes."
            or silent > 0 and "Not every source answered. Try again in a few minutes, or search for a shorter title."
            or "BookOrbit's sources don't have it. Try a shorter title." }) }
    end
    local foot = silent > 0 and kit.note(width, silent == 1 and "1 source didn't answer." or silent .. " sources didn't answer.") or kit.v(0)
    height = height - head:getSize().h - foot:getSize().h
    return kit.col{ head, kit.list(self, width, height, copies, function(copy) return self:row(width, copy) end), foot }
end

--- The source's own title; under it source, format, size and a warning. Only the source's name gives way.
function Copies:row(width, copy)
    local score = kit.text(tostring(copy.score), "strong")
    local facts = kit.text(" · " .. Service.describeCopy(copy), "small", { color = theme.secondary })
    local source = kit.text(copy.indexerName, "small", {
        color = theme.secondary, width = width - theme.u(40) - theme.gap.m - facts:getSize().w,
    })
    return kit.entry(width, theme.u(68), { title = copy.title, subtitle = kit.row{ source, facts }, right = score }, function() self:tapped(copy) end)
end

function Copies:tapped(copy)
    local _, reasons = Service.describeCopy(copy)
    kit.ask(copy.title .. "\n\n" .. copy.score .. " of 100. " .. reasons .. "\n\nFrom " .. copy.indexerName .. ".", {
        { "Close" },
        { "Get this copy", function() self:choose(copy) end },
    })
end

function Copies:choose(copy)
    local item, err = app:busy("Asking for this copy", function() return app.service.requests:choose(self.item, copy) end)
    if item then
        app:back()
        return self.done(item)
    end
    if err.code and err.code:find("^GRAB_") then
        copy.tried = not err.code:find("_CLIENT_") or nil
        self:update()
        return Handle.complain(err)
    end
    if Service.moved(err) or err.code == "RIGHT_WITHDRAWN" then app:back() end
    Handle.finish(nil, err, self.done)
end

return Copies
