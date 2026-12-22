--[[-- What people with more rights do with a request: approve or decline it, and look after what comes. ]]

local Service = require("apps/margin/bookorbit/requests")
local app = require("apps/margin/app")
local kit = require("apps/margin/kit")

local Handle = {}

local EXPLAIN = {
    SUBMIT_DESTINATION_REQUIRED = "BookOrbit doesn't know which library requested books go in. An administrator can choose one in its request settings.",
    BOOK_REQUEST_NOT_CANCELLABLE = "This request is already finished. The next sync shows how it went.",
    GRAB_RELEASE_REFUSED = "This copy can't be used. Choose another.",
    GRAB_SOURCE_REFUSED = "The source didn't give this copy. Choose another.",
    GRAB_VIP_REQUIRED = "The source only gives this copy to paid accounts. Choose another.",
    GRAB_SOURCE_UNAVAILABLE = "The source didn't answer. Try again later, or choose another copy.",
    GRAB_CLIENT_REFUSED = "BookOrbit couldn't start the download. An administrator can check its download client.",
    GRAB_CLIENT_UNAVAILABLE = "BookOrbit couldn't start the download. An administrator can check its download client.",
    RIGHT_WITHDRAWN = "BookOrbit no longer lets your account do this, so Potato stops showing it. An administrator can change that.",
}

function Handle.explain(err)
    local kind = err and err.kind
    if err and EXPLAIN[err.code] then return EXPLAIN[err.code] end
    if kind == "forbidden" then
        return "Your BookOrbit account or API key isn't allowed to do this. An administrator can change that."
    elseif kind == "invalid_request" then
        return "BookOrbit didn't accept this request."
    end
    return app.explain(err)
end

function Handle.complain(err) kit.ask(Handle.explain(err), { { "OK" } }) end

function Handle.by(item)
    local author = (item.authors or {})[1]
    return author and item.title .. " by " .. author or item.title
end

-- done(item) takes the request as BookOrbit answered, done() asks for a fresh list.
function Handle.finish(item, err, done)
    if item then return done(item) end
    if Service.moved(err) then
        done()
        return kit.ask("This request has changed in the meantime. Here is the list as it is now.", { { "OK" } })
    end
    if err.code == "RIGHT_WITHDRAWN" then done() end
    Handle.complain(err)
end

function Handle.approve(item, done)
    local requests = app.service.requests
    local places, err = app:busy("Getting your libraries", function() return requests:libraries(item.mediaKind) end)
    if not places then return Handle.complain(err) end
    if #places == 0 then return kit.ask("This account can't open any library to put the book in.", { { "OK" } }) end
    local place = places[1].id
    for _, library in ipairs(places) do
        if library.id == item.targetLibraryId then place = library.id end
    end
    kit.ask(item.requesterName .. " asks for " .. Handle.by(item) .. "."
        .. (item.note and "\n\n“" .. item.note .. "”" or "")
        .. "\n\n" .. (#places == 1 and "It goes into " .. places[1].name .. "." or "It goes into:"), {
        { "Decline", function()
            kit.prompt({ label = "Decline " .. item.title, hint = "Reason, if you want to give one", action = "Decline", optional = true }, function(reason)
                local declined, decline_err = app:busy("Declining", function() return requests:decline(item, reason) end)
                Handle.finish(declined, decline_err, done)
            end)
        end },
        { "Approve", function()
            local approved, approve_err = app:busy("Approving", function() return requests:approve(item, place) end)
            Handle.finish(approved, approve_err, done)
        end },
    }, #places > 1 and function(width, sheet)
        local rows = kit.col{}
        for i = 1, math.min(#places, 8) do -- what fits; BookOrbit's own choice comes first
            local library = places[i]
            table.insert(rows, kit.choice(width, library.name, library.id == place, function()
                place = library.id
                sheet:update()
            end))
        end
        return rows
    end)
end

return Handle
