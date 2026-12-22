--[[-- What people with more rights do with a request: approve or decline it, and look after what comes. ]]

local Service = require("apps/margin/bookorbit/requests")
local app = require("apps/margin/app")
local kit = require("apps/margin/kit")

local Handle = {}

local EXPLAIN = {
    SUBMIT_DESTINATION_REQUIRED = "BookOrbit doesn't know which library requested books go in. An administrator can choose one in its request settings.",
    SUBMIT_SELF_SERVE_LIMIT = "BookOrbit allows ten books at a time to choose copies for. Choose a copy for one of them, or cancel it, first.",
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
    if kind == "forbidden" and not (err.message or ""):find("book_request_access", 1, true) then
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

--- Libraries to put a book in, and whether BookOrbit has its own choice; nothing after telling the reader why not.
local function destinations(media_kind)
    local places, found = app:busy("Getting your libraries", function() return app.service.requests:libraries(media_kind) end)
    if not places then return Handle.complain(found) end
    if #places == 0 then return kit.ask("This account can't open any library to put the book in.", { { "OK" } }) end
    return places, found
end

--- A row for each library; pick(id) and chosen() keep the choice.
local function libraryRows(width, places, chosen, pick)
    local rows = kit.col{}
    for i = 1, math.min(#places, 8) do -- what fits; BookOrbit's own choice comes first
        table.insert(rows, kit.choice(width, places[i].name, places[i].id == chosen, function() pick(places[i].id) end))
    end
    return rows
end

--- Calls go(library id), after asking when BookOrbit has no library of its own choice for new books.
function Handle.library(go)
    local places, has_default = destinations()
    if not places then return end
    if has_default or #places == 1 then return go(places[1].id) end
    local place = places[1].id
    kit.ask("Which library should it go in?", { { "Cancel" }, { "Continue", function() go(place) end } }, function(width, sheet)
        return libraryRows(width, places, place, function(id)
            place = id
            sheet:update()
        end)
    end)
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
    local places = destinations(item.mediaKind)
    if not places then return end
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
        return libraryRows(width, places, place, function(id)
            place = id
            sheet:update()
        end)
    end)
end

local WEB = "Finish this one in BookOrbit on the web."

--- The title and author BookOrbit read from the file.
local function arrived(review)
    local found = {}
    for _, row in ipairs(review.verification and review.verification.rows or {}) do found[row.field] = row.imported end
    return found.title and Handle.by({ title = found.title, authors = { found.authors } })
end

--- Is what arrived the right book?
function Handle.review(item, done)
    local requests = app.service.requests
    local review, err = app:busy("Looking at what arrived", function() return requests:review(item) end)
    if not review then return Handle.finish(nil, err, done) end
    local got = arrived(review)
    local units = item.download and item.download.releaseUnits
    local why = units and #units > 1 and "What arrived for " .. Handle.by(item) .. " holds several books."
        or not (review.bookDockFileId and review.canFile) and "BookOrbit can't put " .. Handle.by(item) .. " in the library as it is."
    if why then return kit.ask(why .. " " .. WEB, { { "OK" } }) end
    local passed = review.verification and review.verification.passed
    kit.ask(passed and Handle.by(item) .. " has arrived, but BookOrbit didn't put it in the library by itself."
        or (item.userId == requests:rights().me and "You asked for " or item.requesterName .. " asked for ") .. Handle.by(item) .. ".\n\n"
            .. (got and "What arrived is " .. got .. "." or "BookOrbit can't tell what arrived."), {
        { "Wrong book", function()
            local discarded, discard_err = app:busy("Removing it", function() return requests:discard(item) end)
            Handle.finish(discarded, discard_err, done)
        end },
        { "Keep it", function()
            local kept, keep_err = app:busy("Putting it in the library", function() return requests:keep(item) end)
            if not kept and keep_err.kind == "invalid_request" and not keep_err.code then -- its name is taken, or the disk is full
                done()
                return kit.ask("BookOrbit couldn't put this file in the library. " .. WEB, { { "OK" } })
            end
            Handle.finish(kept, keep_err, done)
        end },
    })
end

return Handle
