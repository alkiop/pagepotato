--[[-- The Store: one search, the reader's requests, and books from their own library to read next. ]]

local Geom = require("ui/geometry")
local Handle = require("apps/margin/screens/handle")
local LeftContainer = require("ui/widget/container/leftcontainer")
local Library = require("apps/margin/screens/library")
local Service = require("apps/margin/bookorbit/requests")
local UIManager = require("ui/uimanager")
local app = require("apps/margin/app")
local kit = require("apps/margin/kit")
local theme = require("apps/margin/theme")

local explain, complain, by = Handle.explain, Handle.complain, Handle.by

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
-- Requests, wherever they are shown
---------------------------------------------------------------------------

local queue -- what waits for people who approve; nil for everybody else

--- A screen that shows requests.
local Requesting = kit.Screen:extend{ page = 1 }

function Requesting:setup() self:load(0.2) end

--- Gets the reader's requests, and for approvers what waits for them, in a moment.
function Requesting:load(delay)
    if not app.books:reachable() or not app.service.config:hasKey() then return end
    if self.fetch then UIManager:unschedule(self.fetch) end
    self.fetch = function()
        self.fetch = nil
        local requests = app.service.requests
        local list, err = requests:list({ limit = Service.POLL_LIMIT })
        if list then app.books:setRequests(list.items or {}) else app.books:noteFailure(err) end
        self.problem = err and err.kind == "forbidden" and explain(err) or nil
        local queue_err
        if list and requests:rights().approve then queue, queue_err = requests:queue() end
        if not requests:rights().approve then queue = nil end
        self:update()
        if queue_err and queue_err.code == "RIGHT_WITHDRAWN" then complain(queue_err) end
    end
    UIManager:scheduleIn(delay, self.fetch)
end

function Requesting:onCloseWidget()
    kit.Screen.onCloseWidget(self)
    if self.fetch then UIManager:unschedule(self.fetch) end
end

--- What was asked for, unsent requests first.
local function mine()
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

--- Shows a request as BookOrbit answered; without one, asks for the lists again.
function Requesting:handled(item)
    if not item then return self:load(0) end
    local left = {}
    for _, other in ipairs(queue or {}) do
        other = other.id == item.id and item or other
        if app.service.requests:task(other) then table.insert(left, other) end
    end
    app.books:updateRequest(item)
    queue = queue and left
    self:update()
    if item.status == "approved" then self:load(3) end -- BookOrbit may start fetching by itself
end

--- Runs a change on the server, then shows the request as it answered.
function Requesting:change(item, message, fn)
    local ok, err = app:busy(message, fn)
    if not ok then return complain(err) end
    local function without(list)
        local items = {}
        for _, other in ipairs(list) do
            if other.id ~= item.id then table.insert(items, other) end
        end
        return items
    end
    app.books:setRequests(without(app.books:requests()))
    queue = queue and without(queue)
    self:update()
end

function Requesting:tapped(item)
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
    if Service.onItsWay(item) and app.books:reachable() then
        local now = app:busy("Checking how far it is", function() return requests:get(item.id) end)
        if now then
            item = now
            app.books:updateRequest(item)
            self:update()
        end
    end
    local id = item.fulfilled_book_id
    local book = id and app.books:get(id)
    local missing = (requests:known()[tostring(item.id)] or {}).handled == "missing"
    if book or id and not missing then
        return app:open(book or { id = id, title = item.title, authors = item.authors })
    end
    local _, sentence = Service.describe(item, by(item))
    local settled = item.status == "available" or item.status == "rejected" or item.status == "failed"
    kit.ask(sentence, {
        self.handling and { "Close" } or settled and { "Remove from list", function()
            self:change(item, "Removing the request", function() return requests:dismiss(item.id) end)
        end } or { "Cancel request", function()
            self:change(item, "Cancelling your request", function() return requests:cancel(item.id) end)
        end },
        requests:task(item) == "choose" and { "Choose a copy", function()
            require("apps/margin/screens/copies").open(item, function(answer) self:handled(answer) end)
        end } or not self.handling and { "Close" } or nil,
    })
end

local TASKS = { approve = "Approve?", choose = "Choose a copy", review = "Right book?" }

--- What a request waits for from this reader, among their own requests or those `handling` lists, or nil.
local function taskOf(item, handling)
    local task = not item.queued and app.service.requests:task(item)
    if task and (handling or task ~= "approve") then return task end
end

--- The word a request has in a list, and what a tap on it does.
local function requestWord(item, handling)
    return item.queued and "Not sent yet" or TASKS[taskOf(item, handling)] or (Service.describe(item))
end

function Requesting:open(item)
    local task = taskOf(item, self.handling)
    local act = task == "approve" and Handle.approve or task == "review" and Handle.review
    if act then return act(item, function(answer) self:handled(answer) end) end
    self:tapped(item)
end

---------------------------------------------------------------------------
-- Search results
---------------------------------------------------------------------------

local Results = Requesting:extend{ live = true, turn = turn, setup = function() end }

local find, MyRequests

--- Searches BookOrbit's sources for the same words and shows that here.
function Results:look(field)
    self.library, self.page = nil, 1
    if not app.service.config:hasKey() then return self:update() end
    local found, err = find(self.query, field)
    if not found then
        app.books:noteFailure(err)
        self:update()
        return complain(err)
    end
    for key, value in pairs(found) do self[key] = value end
    self:update()
end

local NOTHING = {
    title = { "Never heard of it.", "Type only the title, without the author. If this is an author's name, search authors." },
    author = { "Nobody by that name.", "Try the last name alone." },
    isbn = { "That number rings no bell.", "BookOrbit found nothing for this ISBN. Try the title." },
    partial = { "Nothing so far.", "Some book sources didn't answer. Try again in a few minutes." },
}

--- In place of requests when the sign-in came from BookOrbit's plugin file, which has no API key.
local function signInFirst(width, height)
    return kit.empty(width, height, "Requests need a proper introduction.", {
        note = "Reading and syncing work as they are. To ask for new books, sign in with your BookOrbit account.",
        button = { "Sign in", function() app:push(require("apps/margin/screens/signin"):new{}) end },
    })
end

local function details(book) app:push(require("apps/margin/screens/book"):new{ book = book }) end

--- What the library has already; the rest is one tap away.
function Results:owned(width, height)
    local head = kit.section(width, "In your library", "Request another", function() self:look("title") end)
    app.books:fetchCovers(self.library, function() self:update() end)
    return kit.col{ head, pagedRows(self, self.library, width, height - head:getSize().h, function(book, row_h)
        local cover_h = row_h - 2 * theme.gap.s
        return kit.entry(width, row_h, {
            lead = kit.cover(book, app.books:coverPath(book), math.floor(cover_h / 1.5), cover_h),
            title = book.title, subtitle = table.concat(book.authors or {}, ", "), right = book.path and "On device",
        }, function() details(book) end)
    end) }
end

--- The reader's own request for a result, or nil.
local function requestFor(result)
    if not result.requested then return end
    local key, unsent = Service.outboxKey(result.candidate), result.item and result.item.queued and result.item
    for _, item in ipairs(mine()) do
        if unsent and item.id and item.title == unsent.title then result.asked = item.id end -- sent since
        if item.queued == key or item.id and item.id == result.asked then return item end
    end
end

--- library: books the reader has, shown before anything is asked of the sources.
-- by: "title", "author" or "isbn". results: Requests.group's, marked by checkGroups; nil when the sources
-- couldn't be asked. partial: a source didn't answer.
-- unchecked: BookOrbit couldn't say what the library has.
function Results:build(width, height)
    if self.library then return self:owned(width, height) end
    if not app.service.config:hasKey() then return signInFirst(width, height) end
    if not self.results then
        local offline = not app.books:reachable()
        return kit.empty(width, height, offline and "Potato is offline." or "Ready when you are.", {
            note = offline and "Looking beyond your own library needs a connection. Check Wi-Fi, then try again."
                or "This looks beyond your own library.",
            button = { offline and "Try again" or "Search", function() self:look(self.by) end },
        })
    end
    local other = self.by == "title" and "author" or "title"
    local head = self.by == "isbn" and kit.v(0) or kit.section(width, "By " .. self.by, "Search " .. other .. "s",
        function() self:look(other) end)
    height = height - head:getSize().h
    if #self.results == 0 then
        local nothing = NOTHING[self.partial and "partial" or self.by]
        return kit.col{ head, kit.empty(width, height, nothing[1], { note = nothing[2] }) }
    end
    local foot = self.partial and kit.note(width, "Some sources didn't answer, so this may not be everything.") or kit.v(0)
    return kit.col{ head, pagedRows(self, self.results, width, height - foot:getSize().h, function(result, row_h)
        local book, item = result.candidate, requestFor(result)
        if result.item and not item then result.requested, result.asked = nil, nil end -- cancelled from here
        result.item = item
        local subtitle = table.concat(book.authors or {}, ", ")
        if book.publishedYear then subtitle = subtitle .. (subtitle ~= "" and ", " or "") .. book.publishedYear end
        if result.asked and not result.requested and not result.owned then
            subtitle = subtitle .. (subtitle ~= "" and " · " or "") .. "Someone has asked for this"
        end
        local state = result.owned and "In library" or item and requestWord(item) or result.requested and "Requested"
        return kit.entry(width, row_h, {
            title = book.title or book.displayTitle, subtitle = subtitle,
            right = state or kit.pill("Request", nil, { color = theme.blue }),
        }, function()
            if result.owned then
                local owned = app.books:get(result.owned)
                if owned then details(owned) end
            elseif item then self:open(item)
            elseif result.requested then app:push(MyRequests:new{})
            else self:confirm(result) end
        end)
    end), foot }
end

function Results:confirm(result)
    local book = result.candidate
    local languages = app.service.requests:languageChoices({ book, unpack(result.others) })
    local language = languages[1]
    local requests = app.service.requests
    local choose = requests:rights().choose and not result.asked -- what someone else asked for is theirs to look after
    local function send(library_id)
        local sent, err = app:busy("Sending your request", function()
            return requests:submit(book, { others = result.others, language = language, queue_if_offline = not library_id, choose_for = library_id })
        end)
        if not sent then return complain(err) end
        result.requested = true
        if sent.request then
            result.asked = sent.request.id
            local items = { sent.request }
            for _, item in ipairs(app.books:requests()) do
                if item.id ~= sent.request.id then table.insert(items, item) end
            end
            app.books:setRequests(items)
        end
        self:update()
        if library_id and requests:task(sent.request) == "choose" then
            require("apps/margin/screens/copies").open(sent.request, function(item)
                if item then app.books:updateRequest(item) end
            end)
        elseif sent.queued then
            kit.ask("Can't reach your library right now. Potato sends this request at the next sync.", { { "OK" } })
        elseif sent.subscribed then
            kit.ask("Added you to the request that was already there.", { { "OK" } })
        end
    end
    kit.ask("Request " .. by({ title = book.title or book.displayTitle, authors = book.authors }) .. "?"
        .. (self.unchecked and "\n\nPotato couldn't check whether your library already has it." or ""), {
        { "Cancel" },
        choose and { "Choose a copy", function() Handle.library(send) end } or { "Request", function() send() end },
    }, #languages > 1 and function(_, sheet)
        local items = {}
        for i, code in ipairs(languages) do items[i] = { code, Service.languageName(code) } end
        return kit.segment(items, language, function(code)
            language = code
            sheet:update()
        end)
    end)
end

--- What Results shows, or nil and what went wrong.
function find(query, field)
    return app:busy("Searching for “" .. query .. "”", function()
        local requests = app.service.requests
        local found, err = requests:search({ [field] = query })
        if not found then return nil, err end
        local groups = Service.group(found.candidates)
        return {
            by = field, results = groups, partial = found.timed_out or #found.providers > 0,
            unchecked = not requests:checkGroups(groups),
        }
    end)
end

--- The reader's own library first; BookOrbit's sources when it has nothing.
local function search(query)
    local digits = query:gsub("[%s-]", "")
    local isbn = (#digits == 13 or #digits == 10) and digits:match("^%d+[%dXx]$")
    local page = { title = "“" .. query .. "”", query = isbn or query, by = isbn and "isbn" or "title" }
    local library = app.books:list{ q = query, sort = "title" }
    if #library > 0 or not app.service.config:hasKey() then
        page.library = #library > 0 and library or nil
        return app:push(Results:new(page))
    end
    local found, err = find(page.query, page.by)
    if found then
        for key, value in pairs(found) do page[key] = value end
    elseif err.kind == "network" or err.kind == "timeout" then app.books:noteFailure(err)
    else return complain(err) end
    app:push(Results:new(page))
end

local function askSearch() kit.prompt({ hint = "Title, author or ISBN", action = "Search" }, search) end

---------------------------------------------------------------------------
-- My requests
---------------------------------------------------------------------------

MyRequests = Requesting:extend{ title = "My requests", live = true, turn = turn }

function MyRequests:build(width, height)
    if not app.service.config:hasKey() then return signInFirst(width, height) end
    local waiting = queue or {}
    local handling = self.handling and queue
    local items = handling and waiting or mine()
    local other = handling and "Yours" or #waiting > 0 and "To handle (" .. #waiting .. ")" or nil
    local label = other and kit.section(width, handling and "To handle" or "Yours", other, function()
        self.handling, self.page = not self.handling, 1
        self:update()
    end) or kit.v("s")
    height = height - label:getSize().h
    if self.problem then return kit.col{ label, kit.empty(width, height, "No requests from this account.", { note = self.problem }) } end
    if #items == 0 then
        return kit.col{ label, handling and kit.empty(width, height, "All caught up.", { note = "Nobody is waiting for you." })
            or kit.empty(width, height, "Nothing on order.", {
                note = "Ask for a book your library doesn't have. It downloads here once it's approved.",
                button = { "Find a book", function() app:back(); askSearch() end },
            }) }
    end
    return kit.col{ label, pagedRows(self, items, width, height, function(item, row_h)
        local subtitle = table.concat(item.authors or {}, ", ")
        if handling then
            subtitle = subtitle .. (subtitle ~= "" and " · " or "") .. (item.mediaKind == "audiobook" and "Audiobook · " or "") .. "for " .. item.requesterName
        end
        return kit.entry(width, row_h, {
            title = item.title, subtitle = subtitle,
            right = requestWord(item, handling),
        }, function() self:open(item) end)
    end) }
end

---------------------------------------------------------------------------
-- The tab
---------------------------------------------------------------------------

local Store = Requesting:extend{ tab = "store", title = "Store" }

function Store:setup()
    queue = nil -- may be another account's by now
    Requesting.setup(self)
end

function Store:subtitle() return "Find your next book" end

--- The state of the reader's requests in a few words.
local function requestsLine()
    local items = mine()
    local coming, waiting, parts = 0, 0, {}
    for _, item in ipairs(items) do
        if Service.onItsWay(item) or item.status == "needs_review" then coming = coming + 1
        elseif item.queued or item.status == "pending" or item.status == "approved" then waiting = waiting + 1 end
    end
    if coming > 0 then table.insert(parts, coming .. " on the way") end
    if waiting > 0 then table.insert(parts, waiting .. " waiting") end
    if queue and #queue > 0 then table.insert(parts, #queue .. " to handle") end
    if #parts > 0 then return table.concat(parts, ", ") end
    return #items == 0 and "None yet" or #items == 1 and "1 request" or #items .. " requests"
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
        kit.v("s"), searchField(width, "Find any book by title or author", askSearch), kit.v("m"),
        kit.rule(width),
        kit.link(width, kit.text("My requests", "strong"),
            not app.service.config:hasKey() and "Sign in to use" or self.problem and "Not available" or requestsLine(), function() app:push(MyRequests:new{}) end),
        kit.v("s"),
    }
    return kit.col{ head, self:discover(width, height - head:getSize().h) }
end

local function openGenre(genre)
    local ids, err = app:busy("Getting " .. genre.name, function() return app.books:genreIds(genre.id) end)
    if not ids then return complain(err) end
    Library.open(genre.name, { ids = ids })
end

local Genres = kit.Screen:extend{ title = "Genres", live = true }

function Genres:build(width, height)
    return kit.list(self, width, height, app.books:genres(), function(genre)
        return kit.item(width, genre.name, tostring(genre.bookCount or ""), function() openGenre(genre) end)
    end)
end

--- Books of the reader's own to read next, and genres to look through.
function Store:discover(width, height)
    local books = app.books:discover()
    if #books == 0 then
        if app.syncing then return kit.empty(width, height, "Getting your library") end
        local has_books = #app.books:list{} > 0
        return kit.empty(width, height, has_books and "This shelf hasn't arrived yet." or "The shelves are bare.", {
            note = has_books and "Your books are safe in Library. Sync to try again."
                or "Books from your library show up here after a sync.",
            button = { "Sync now", function() app:sync("manual") end },
        })
    end
    local columns, gap = 4, theme.gap.m
    local w = math.floor((width - (columns - 1) * gap) / columns)
    local shown = { unpack(books, 1, columns) }
    app.books:fetchCovers(shown, function() self:update() end)
    local shelf = kit.row{ align = "top" }
    for i, book in ipairs(shown) do
        if i > 1 then table.insert(shelf, kit.h(gap)) end
        local title = kit.para(book.title, "caption", w, { lines = 2 })
        table.insert(shelf, kit.col{
            kit.tap(kit.col{
                kit.cover(book, app.books:coverPath(book), w, math.floor(w * 1.5)),
                kit.v("s"), title, kit.v(math.max(0, 2 * title:getLineHeight() - title:getSize().h)),
            }, function() details(book) end, function() require("apps/margin/screens/book").menu(book) end),
            kit.pill(book.path and "Read" or "Get", function()
                if book.path then return app:open(book) end
                app:download(book)
                app:refresh()
            end, { width = w, color = not book.path and theme.blue or nil }),
        })
    end
    local content = kit.col{
        kit.section(width, "From your library", "See all", function()
            Library.open("From your library", { books = function() return app.books:discover() end })
        end),
        shelf, kit.v("s"),
    }
    local genres = app.books:genres()
    local across, space = 3, theme.gap.l
    local cell = math.floor((width - (across - 1) * space) / across)
    local rows = math.floor((height - content:getSize().h - theme.touch) / (theme.u(50) + theme.hairline))
    if #genres == 0 or rows < 1 then return content end
    local more = #genres > rows * across
    table.insert(content, kit.section(width, "Browse by genre", more and "See all" or nil, function() app:push(Genres:new{}) end))
    for first = 1, math.min(#genres, rows * across), across do
        local line = kit.row{}
        for i = first, math.min(#genres, first + across - 1) do
            if i > first then table.insert(line, kit.h(space)) end
            table.insert(line, kit.item(cell, genres[i].name, kit.icon("forward", theme.u(14)), function() openGenre(genres[i]) end))
        end
        table.insert(content, line)
    end
    return content
end

return Store
