--[[-- Discover (the library's own books), and requests for the ones it lacks. ]]

local CenterContainer = require("ui/widget/container/centercontainer")
local Geom = require("ui/geometry")
local LeftContainer = require("ui/widget/container/leftcontainer")
local Library = require("apps/margin/screens/library")
local Service = require("apps/margin/bookorbit/requests")
local UIManager = require("ui/uimanager")
local app = require("apps/margin/app")
local kit = require("apps/margin/kit")
local theme = require("apps/margin/theme")

local STATUS = { pending = "Pending", approved = "Approved", fulfilled = "Fulfilled", declined = "Declined" }

local function explain(err)
    local kind = err and err.kind
    if err and err.code == "SUBMIT_DESTINATION_REQUIRED" then
        return "BookOrbit doesn't know which library requested books go in. An administrator can choose one in its request settings."
    elseif err and err.code == "BOOK_REQUEST_NOT_CANCELLABLE" then
        return "This request is already finished. The next sync shows how it went."
    elseif kind == "forbidden" then
        return "Your BookOrbit account or API key isn't allowed to do this. An administrator can change that."
    elseif kind == "invalid_request" then
        return "BookOrbit didn't accept this request."
    end
    return app.explain(err)
end

local function complain(err) kit.ask(explain(err), { { "OK" } }) end

local function by(item)
    local author = (item.authors or {})[1]
    return author and item.title .. " by " .. author or item.title
end

--- As many rows as fit, and the pager under them. Sets screen.pages.
local function pagedRows(screen, items, width, height, row)
    height = height - theme.touch
    local per_page = math.max(1, math.floor(height / theme.u(68)))
    local row_h = math.floor(height / per_page)
    screen.pages = math.max(1, math.ceil(#items / per_page))
    screen.page = math.min(screen.page, screen.pages)
    local rows = kit.col{}
    for i = (screen.page - 1) * per_page + 1, math.min(#items, screen.page * per_page) do
        table.insert(rows, row(items[i], row_h))
    end
    return kit.col{
        rows, kit.v(height - rows:getSize().h),
        kit.pager(width, screen.page, screen.pages, function(step) screen:turn(step) end),
    }
end

local function turn(self, step)
    local page = math.max(1, math.min(self.pages or 1, self.page + step))
    if page ~= self.page then
        self.page = page
        self:update()
    end
end

---------------------------------------------------------------------------
-- Search results
---------------------------------------------------------------------------

local Results = kit.Screen:extend{ page = 1, live = true, turn = turn }

local find

--- by: "title", "author" or "isbn". results: Requests.group's, marked by checkGroups. partial: a source didn't answer.
-- unchecked: BookOrbit couldn't say what the library has.
function Results:build(width, height)
    local other = self.by == "title" and "author" or "title"
    local head = self.by == "isbn" and kit.v(0) or kit.section(width, "By " .. self.by, "Search " .. other .. "s", function()
        for key, value in pairs(find(self.query, other) or {}) do self[key] = value end
        self.page = 1
        self:update()
    end)
    if #self.results == 0 then
        return kit.col{ head, kit.v("l"), kit.para(self.partial and "Some book sources didn't answer. Try again in a few minutes."
            or self.by == "isbn" and "BookOrbit found nothing for this ISBN. Try the title."
            or self.by == "author" and "Nothing by this author. Try the last name alone."
            or "Nothing with this title. Type only the title, without the author. If this is an author's name, search authors.", "prose", width) }
    end
    height = height - head:getSize().h
    local foot = self.partial and kit.note(width, "Some sources didn't answer, so this may not be everything.") or kit.v(0)
    return kit.col{ head, pagedRows(self, self.results, width, height - foot:getSize().h, function(result, row_h)
        local book = result.candidate
        local subtitle = table.concat(book.authors or {}, ", ")
        if book.publishedYear then subtitle = subtitle .. (subtitle ~= "" and ", " or "") .. book.publishedYear end
        if result.asked and not result.requested and not result.owned then
            subtitle = subtitle .. (subtitle ~= "" and " · " or "") .. "Someone has asked for this"
        end
        local state = result.owned and "In library" or result.requested and "Requested"
        return kit.entry(width, row_h, {
            title = book.title or book.displayTitle, subtitle = subtitle,
            right = state or kit.pill("Request", nil, { color = theme.blue }),
        }, function()
            if result.owned then
                local owned = app.books:get(result.owned)
                if owned then app:push(require("apps/margin/screens/book"):new{ book = owned }) end
            elseif not result.requested then self:confirm(result) end
        end)
    end), foot }
end

function Results:confirm(result)
    local book = result.candidate
    local languages = app.service.requests:languageChoices({ book, unpack(result.others) })
    local language = languages[1]
    kit.ask("Request " .. by({ title = book.title or book.displayTitle, authors = book.authors }) .. "?"
        .. (self.unchecked and "\n\nPotato couldn't check whether your library already has it." or ""), {
        { "Cancel" },
        { "Request", function()
            local sent, err = app:busy("Sending your request", function()
                return app.service.requests:submit(book, { others = result.others, language = language, queue_if_offline = true })
            end)
            if not sent then return complain(err) end
            result.requested = true
            if sent.request then
                local items = { sent.request }
                for _, item in ipairs(app.books:requests()) do
                    if item.id ~= sent.request.id then table.insert(items, item) end
                end
                app.books:setRequests(items)
            end
            self:update()
            if sent.queued then
                kit.ask("Can't reach your library right now. Potato sends this request at the next sync.", { { "OK" } })
            elseif sent.subscribed then
                kit.ask("Added you to the request that was already there.", { { "OK" } })
            end
        end },
    }, #languages > 1 and function(_, sheet)
        local items = {}
        for i, code in ipairs(languages) do items[i] = { code, Service.languageName(code) } end
        return kit.segment(items, language, function(code)
            language = code
            sheet:update()
        end)
    end)
end

--- What Results shows, or nil after telling the reader what went wrong.
function find(query, field)
    local results, err = app:busy("Searching for “" .. query .. "”", function()
        local requests = app.service.requests
        local found, search_err = requests:search({ [field] = query })
        if not found then return nil, search_err end
        local groups = Service.group(found.candidates)
        return {
            title = "“" .. query .. "”", query = query, by = field, results = groups, partial = found.timed_out or #found.providers > 0,
            unchecked = not requests:checkGroups(groups),
        }
    end)
    if not results then return complain(err) end
    return results
end

local function search(query)
    local digits = query:gsub("[%s-]", "")
    local isbn = (#digits == 13 or #digits == 10) and digits:match("^%d+[%dXx]$")
    local results = find(isbn or query, isbn and "isbn" or "title")
    if results then app:push(Results:new(results)) end
end

---------------------------------------------------------------------------
-- The tab
---------------------------------------------------------------------------

local Store = kit.Screen:extend{ tab = "store", title = "Store", page = 1, turn = turn, segment = "discover" }

function Store:setup()
    if not app.books:reachable() then return end
    self.fetch = function()
        self.fetch = nil
        local list, err = app.service.requests:list({ limit = Service.POLL_LIMIT })
        if list then app.books:setRequests(list.items or {}) else app.books:noteFailure(err) end
        self.problem = err and err.kind == "forbidden" and explain(err) or nil
        self:update()
    end
    UIManager:scheduleIn(0.2, self.fetch)
end

function Store:onCloseWidget()
    kit.Screen.onCloseWidget(self)
    if self.fetch then UIManager:unschedule(self.fetch) end
end

--- Runs a change on the server, then shows the request as it answered.
function Store:change(item, message, fn)
    local ok, err = app:busy(message, fn)
    if not ok then return complain(err) end
    local items = {}
    for _, other in ipairs(app.books:requests()) do
        if other.id ~= item.id then table.insert(items, other) end
    end
    app.books:setRequests(items)
    self:update()
end

function Store:tapped(item)
    local requests = app.service.requests
    if item.queued then
        return kit.ask(by(item) .. (item.error and " couldn't be sent. " .. explain(item.error) .. "\n\nPotato tries again when you tap Sync now."
            or " has not been sent yet. Potato sends it at the next sync."), {
            { "Remove", function()
                app.service.outbox:remove(item.queued)
                self:update()
            end },
            { "Close" },
        })
    end
    local state = item.margin_state
    if state == "fulfilled" and item.fulfilled_book_id then
        return app:open(app.books:get(item.fulfilled_book_id)
            or { id = item.fulfilled_book_id, title = item.title, authors = item.authors })
    elseif state == "declined" then
        local reason = item.decisionNote or item.statusReason
        kit.ask((item.status == "failed" and "BookOrbit couldn't get " .. by(item) .. "." or by(item) .. " was declined.") .. (reason and "\n\n" .. reason or ""), {
            { "Remove from list", function()
                self:change(item, "Removing the request", function() return requests:dismiss(item.id) end)
            end },
            { "Close" },
        })
    else
        kit.ask(by(item) .. (state == "pending" and " is waiting for approval."
            or " is approved. It downloads to this device once BookOrbit has it."), {
            state ~= "fulfilled" and { "Cancel request", function()
                self:change(item, "Cancelling your request", function() return requests:cancel(item.id) end)
            end } or { "Remove from list", function()
                self:change(item, "Removing the request", function() return requests:dismiss(item.id) end)
            end },
            { "Close" },
        })
    end
end

function Store:items()
    local items = {}
    for _, entry in ipairs((app.service.outbox:entries())) do
        if entry.kind == "request" then
            local body = entry.payload.body
            table.insert(items, { title = body.title, authors = body.authors, queued = entry.key, error = entry.blocked and entry.error })
        end
    end
    for _, item in ipairs(app.books:requests()) do table.insert(items, item) end
    return items
end

--- Looks like a field, opens the keyboard.
local function searchField(width, hint, on_tap)
    local line = theme.u(1)
    local height = theme.u(42)
    return kit.tap(kit.outline(LeftContainer:new{
        dimen = Geom:new{ w = width - 2 * line, h = height - 2 * line },
        kit.row{ kit.h("m"), kit.icon("search"), kit.h("s"), kit.text(hint, "body", { color = theme.secondary }) },
    }, { radius = math.floor(height / 2) }), on_tap)
end

function Store:build(width, height)
    local head = kit.col{
        CenterContainer:new{
            dimen = Geom:new{ w = width, h = theme.touch },
            kit.segment({ { "discover", "Discover" }, { "requests", "Requests" } }, self.segment, function(segment)
                self.segment, self.page = segment, 1
                self:update()
            end, math.floor(width * 0.7)),
        },
        kit.v("m"),
        self.segment == "discover"
            and searchField(width, "Search your library", Library.find)
            or searchField(width, "Find a book to request", function()
                kit.prompt({ hint = "Title or ISBN", action = "Search" }, search)
            end),
        kit.v("m"),
    }
    return kit.col{ head, self[self.segment](self, width, height - head:getSize().h) }
end

local function openGenre(genre)
    local ids, err = app:busy("Getting " .. genre.name, function() return app.books:genreIds(genre.id) end)
    if not ids then return complain(err) end
    Library.open(genre.name, { ids = ids })
end

--- Genre names as pills, as many as fit in `rows` lines; the rest are behind See all.
local function genrePills(genres, width, rows)
    local lines, line, line_w = kit.col{}, kit.row{}, 0
    for _, genre in ipairs(genres) do
        local pill = kit.pill(genre.name, function() openGenre(genre) end)
        local w = pill:getSize().w
        if line_w > 0 and line_w + theme.gap.s + w > width then
            table.insert(lines, line)
            line, line_w = kit.row{}, 0
            if #lines == rows then return lines end
        end
        if line_w > 0 then
            table.insert(line, kit.h("s"))
            line_w = line_w + theme.gap.s
        end
        table.insert(line, pill)
        line_w = line_w + w
    end
    table.insert(lines, line)
    return lines
end

local Genres = kit.Screen:extend{ title = "Genres", live = true }

function Genres:build(width, height)
    return kit.list(self, width, height, app.books:genres(), function(genre)
        return kit.item(width, genre.name, tostring(genre.bookCount or ""), function() openGenre(genre) end)
    end)
end

function Store:discover(width, height)
    local books = app.books:discover()
    if #books == 0 then
        return kit.col{ kit.v("m"), kit.para("Books from your library show up here after a sync.", "body", width) }
    end
    local columns, gap = 4, theme.gap.m
    local w = math.floor((width - (columns - 1) * gap) / columns)
    local shown = { unpack(books, 1, columns) }
    app.books:fetchCovers(shown, function() self:update() end)
    local shelf = kit.row{ align = "top" }
    for i, book in ipairs(shown) do
        if i > 1 then table.insert(shelf, kit.h(gap)) end
        local function details() app:push(require("apps/margin/screens/book"):new{ book = book }) end
        table.insert(shelf, kit.col{
            kit.tap(kit.col{
                kit.cover(book, app.books:coverPath(book), w, math.floor(w * 1.5)),
                kit.v("s"),
                kit.text(book.title, "caption", { width = w }),
            }, details, function() require("apps/margin/screens/book").menu(book) end),
            kit.pill(book.path and "On device" or "Get", function()
                if book.path then return app:open(book) end
                app:download(book)
                app:refresh()
            end, { width = w, color = not book.path and theme.blue or nil }),
        })
    end
    local content = kit.col{
        kit.section(width, "Discover", "See all", function()
            Library.open("Discover", { books = function() return app.books:discover() end })
        end),
        kit.v("s"),
        shelf,
        kit.v("l"),
    }
    local genres = app.books:genres()
    if #genres > 0 then
        local rows = math.floor((height - kit.col{ content }:getSize().h - theme.touch) / theme.touch)
        content = kit.col{
            content,
            kit.section(width, "Browse genres", "See all", function() app:push(Genres:new{}) end),
            genrePills(genres, width, math.max(1, math.min(4, rows))),
        }
    end
    return content
end

function Store:requests(width, height)
    local items = self:items()
    if self.problem or #items == 0 then
        return kit.col{ kit.v("m"), kit.para(self.problem or
            "You have no requests. Find a book your library doesn't have, and it downloads here once it's approved.", "body", width) }
    end
    local label = kit.section(width, "My requests")
    return kit.col{ label, pagedRows(self, items, width, height - label:getSize().h, function(item, row_h)
        return kit.entry(width, row_h, {
            title = item.title, subtitle = table.concat(item.authors or {}, ", "),
            right = item.queued and "Not sent yet" or item.status == "failed" and "Failed" or STATUS[item.margin_state],
        }, function() self:tapped(item) end)
    end) }
end

return Store
