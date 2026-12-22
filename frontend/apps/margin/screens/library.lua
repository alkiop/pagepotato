--[[--
The library, and with `title` set a pushed page of it: one collection (ids), one
series, what a search found (q), or a function that lists them (books).
]]

local NetworkMgr = require("ui/network/manager")
local UIManager = require("ui/uimanager")
local app = require("apps/margin/app")
local kit = require("apps/margin/kit")
local theme = require("apps/margin/theme")
local util = require("util")

local Library = kit.Screen:extend{ tab = "library", page = 1 }

local COLUMNS, ROWS, LIST_ROWS = 4, 2, 8

-- mode: books | lists; filter, sort and view apply to books.
local DEFAULTS = { mode = "books", filter = "all", sort = "added", view = "grid" }
-- id, name in the sheet, what the subtitle adds to the count
local FILTERS = { { "all", "All", "" }, { "reading", "Reading", " in progress" }, { "device", "On this device", " on this device" },
    { "cloud", "Not downloaded", " not downloaded" }, { "finished", "Finished", " finished" } }
-- order for books:list, name in the sheet, the subtitle's words
local SORTS = { { "added", "Newest", "newest first" }, { "title", "Title", "by title" }, { "author", "Author", "by author" } }

-- A line for the potato, and the plain fact.
local EMPTY = {
    reading = { "Nobody is reading. Except the potato.", "Books you start stay here until you finish them." },
    device = { "One potato, no books.", "Open a book and it downloads to this device." },
    cloud = { "Nothing left to download.", "Every book in your library is on this device." },
    finished = { "Nothing finished yet. No hurry.", "Books you finish are kept here." },
    lists = { "No collections or series.", "Collections you make in BookOrbit show up here after a sync." },
}

local function named(options, id)
    for _, option in ipairs(options) do if option[1] == id then return option end end
    return options[1]
end

function Library:setup()
    self.prefs = G_reader_settings:readSetting("margin_library", {})
    for what, value in pairs(DEFAULTS) do self.prefs[what] = self.prefs[what] or value end
    -- app:go("library", { scope =, sort =, search = true }) from elsewhere.
    if self.scope then self.prefs.mode, self.prefs.filter = "books", self.scope end
    if self.sort then self.prefs.sort = self.sort end
    if self.search then UIManager:nextTick(Library.find) end
end

--- Changes one remembered choice and starts again at the first page.
function Library:choose(what, value)
    self.prefs[what], self.page = value, 1
    G_reader_settings:flush()
    self:update()
end

function Library:turn(step)
    local page = math.max(1, math.min(self.pages or 1, self.page + step))
    if page ~= self.page then
        self.page = page
        self:update()
    end
end

--- A pushed page of books. args: ids (a set), series, q or books (a function).
function Library.open(title, args)
    args.title, args.tab, args.live = title, false, true
    app:push(Library:new(args))
end

function Library.find()
    kit.prompt({ hint = "Title, author or series", action = "Search" }, function(q)
        Library.open("“" .. q .. "”", { q = q })
    end)
end

local function count(n) return n == 0 and "No books" or n == 1 and "1 book" or n .. " books" end

function Library:heading() return "Library" end
function Library:subtitle()
    if self.prefs.mode == "lists" then
        local collections, series = #app.books:collections(), #app.books:series()
        return collections .. (collections == 1 and " collection, " or " collections, ") .. series .. " series"
    end
    local n = #app.books:list{ filter = self.prefs.filter }
    local text = count(n) .. named(FILTERS, self.prefs.filter)[3]
    return n > 0 and text .. ", " .. named(SORTS, self.prefs.sort)[3] or text
end

--- Order, filter and view in one sheet. The page behind it changes once, when it closes.
function Library:options()
    local prefs, before = self.prefs, util.tableDeepCopy(self.prefs)
    local counts = {}
    for _, filter in ipairs(FILTERS) do counts[filter[1]] = #app.books:list{ filter = filter[1] } end
    kit.sheet(function(width, sheet)
        local function set(what)
            return function(value)
                prefs[what] = value
                sheet:update()
            end
        end
        local content = kit.col{
            kit.text("Sort by", "strong"), kit.v("s"),
            kit.segment(SORTS, prefs.sort, set("sort"), width), kit.v("m"),
            kit.text("Show", "strong"),
        }
        for _, filter in ipairs(FILTERS) do
            local id = filter[1]
            local right = kit.row{ kit.text(tostring(counts[id]), "body", { color = theme.secondary }), kit.h("m"),
                id == prefs.filter and kit.icon("check") or kit.h(theme.u(20)) }
            table.insert(content, kit.item(width, filter[2], right, function() set("filter")(id) end))
        end
        table.insert(content, kit.v("m"))
        table.insert(content, kit.spread(width,
            kit.segment({ { "grid", "Covers" }, { "list", "List" } }, prefs.view, set("view")),
            kit.button("Done", function() sheet:onClose() end)))
        return content
    end, function()
        if util.tableEquals(prefs, before) then return end
        self.page = 1
        G_reader_settings:flush()
        self:update()
    end)
end

function Library:controls(width)
    local prefs = self.prefs
    return kit.spread(width, kit.segment({ { "books", "Books" }, { "lists", "Collections" } }, prefs.mode,
        function(mode) self:choose("mode", mode) end),
        prefs.mode == "books" and kit.pill("Sort and filter", function() self:options() end,
            { icon = "sliders", on = prefs.filter ~= "all" }) or kit.h(0))
end

local function status(book)
    if book.finished then return "Finished" end
    if book.is_new then return "New" end
    if book.percent > 0 then return math.floor(book.percent * 100 + 0.5) .. "%" end
end

local function open(book) return function() app:open(book) end end
local function menu(book) return function() require("apps/margin/screens/book").menu(book) end end

--- "Wells" at the left; at the right how far it is, and a cloud when it isn't on this device.
local function byline(book, width)
    local right = kit.row{}
    if book.finished then
        table.insert(right, kit.icon("check", theme.u(16)))
    elseif status(book) then
        table.insert(right, kit.text(status(book), "small_strong", { color = theme.blue }))
    end
    if not book.path then
        if #right > 0 then table.insert(right, kit.h("xs")) end
        table.insert(right, kit.icon("cloud", theme.u(18)))
    end
    local surname = ((book.authors or {})[1] or ""):match("%S*$")
    return kit.spread(width, kit.text(surname, "small", {
        width = width - right:getSize().w - theme.gap.xs, color = theme.secondary,
    }), right)
end

function Library:grid(books, width, height)
    local gap = theme.gap.m
    local cell_w = math.floor((width - (COLUMNS - 1) * gap) / COLUMNS)
    local words = kit.book({ title = "" }, nil, cell_w, 0, byline({ percent = 0 }, cell_w)):getSize().h
    local cover_h = math.floor(math.min(cell_w * 1.5, height / ROWS - words - gap))
    local cover_w = math.floor(cover_h / 1.5)
    local grid = kit.col{}
    for first = 1, #books, COLUMNS do
        local row = kit.row{ align = "top" }
        for i = first, math.min(#books, first + COLUMNS - 1) do
            local book = books[i]
            if i > first then table.insert(row, kit.h(math.floor((width - COLUMNS * cover_w) / (COLUMNS - 1)))) end
            table.insert(row, kit.tap(kit.book(book, app.books:coverPath(book), cover_w, cover_h, byline(book, cover_w)),
                open(book), menu(book)))
        end
        table.insert(grid, row)
        table.insert(grid, kit.v(gap))
    end
    return grid
end

function Library:list(books, width, height)
    local row_h = math.floor(height / LIST_ROWS)
    local cover_h = row_h - 2 * theme.gap.s
    local rows = kit.col{}
    for _, book in ipairs(books) do
        table.insert(rows, kit.entry(width, row_h, {
            lead = kit.cover(book, app.books:coverPath(book), math.floor(cover_h / 1.5), cover_h),
            title = book.title,
            subtitle = table.concat(book.authors or {}, ", "),
            mark = not book.path and "cloud",
            right = status(book),
        }, open(book), menu(book)))
    end
    return rows
end

--- Collections, then series: a name, what it is, and how many books.
function Library:lists(width, height)
    local groups = {}
    for _, kind in ipairs({ "collections", "series" }) do
        for _, group in ipairs(app.books[kind](app.books)) do table.insert(groups, group) end
    end
    return kit.list(self, width, height, groups, function(group)
        return kit.entry(width, theme.u(64), {
            title = group.title, subtitle = group.series and "Series" or "Collection", right = count(group.count),
        }, function()
            Library.open(group.title, group.series and { series = group.series } or { ids = group.ids })
        end)
    end), #groups
end

--- A library without books, here and on Home: being fetched, out of reach, or really empty.
function Library.vacant(width, height)
    if app.syncing then
        return kit.empty(width, height, "Fetching your books", { note = "The first time can take a few minutes." })
    end
    local err = app.sync_error or not NetworkMgr:isConnected() and { kind = "network" }
    return kit.empty(width, height, err and "No books here yet." or "Just a potato so far.", {
        note = err and app.explain(err) or "Books you add in BookOrbit show up here after a sync.",
        button = { err and "Try again" or "Sync now", function() app:sync("manual") end },
    })
end

function Library:build(width, height)
    local head = kit.v("s")
    if self.tab then
        head = kit.col{ self:controls(width), kit.v("m") }
        if self.prefs.mode == "lists" then
            height = height - head:getSize().h
            local lists, n = self:lists(width, height)
            return kit.col{ head, n > 0 and lists or kit.empty(width, height, EMPTY.lists[1], { note = EMPTY.lists[2] }) }
        end
        self.turn = Library.turn -- kit.list put its own here
    end
    height = height - head:getSize().h - theme.touch -- the pager

    local filter, view = self.tab and self.prefs.filter or "all", self.prefs.view
    local books = self.books and self.books() or app.books:list{
        filter = filter ~= "all" and filter or nil,
        sort = self.series and "series" or named(SORTS, self.prefs.sort)[1],
        q = self.q, ids = self.ids, series = self.series,
    }
    if #books == 0 then
        local page
        if self.q then
            page = kit.empty(width, height, "No match for " .. self.title, { note = "If your library doesn't have it, you can request it.",
                button = { "Go to the Store", function() app:go("store") end } })
        elseif self.title then page = kit.empty(width, height, "No books here.")
        elseif filter == "all" or #app.books:list() == 0 then page = Library.vacant(width, height)
        else
            page = kit.empty(width, height, EMPTY[filter][1], { note = EMPTY[filter][2],
                button = { "Show all books", function() self:choose("filter", "all") end } })
        end
        return kit.col{ head, page }
    end

    local per_page = view == "grid" and COLUMNS * ROWS or LIST_ROWS
    self.pages = math.ceil(#books / per_page)
    self.page = math.max(1, math.min(self.page, self.pages))
    local shown = { unpack(books, (self.page - 1) * per_page + 1, self.page * per_page) }
    app.books:fetchCovers(shown, function() self:update() end)
    local page = self[view](self, shown, width, height)
    return kit.col{
        head, page, kit.v(height - page:getSize().h),
        kit.pager(width, self.page, self.pages, function(step) self:turn(step) end),
    }
end

return Library
