--[[--
The library, and with `title` set a pushed page of it: one collection (ids), one
series, what a search found (q), or a function that lists them (books).
]]

local BottomContainer = require("ui/widget/container/bottomcontainer")
local CenterContainer = require("ui/widget/container/centercontainer")
local Geom = require("ui/geometry")
local OverlapGroup = require("ui/widget/overlapgroup")
local UIManager = require("ui/uimanager")
local app = require("apps/margin/app")
local kit = require("apps/margin/kit")
local theme = require("apps/margin/theme")

local Library = kit.Screen:extend{ tab = "library", page = 1 }

local COLUMNS, ROWS, LIST_ROWS = 3, 3, 8

-- mode: books | lists; filter, sort and view apply to books.
local DEFAULTS = { mode = "books", filter = "all", sort = "added", view = "grid" }
local FILTERS = { { "all", "All" }, { "reading", "Reading" }, { "device", "On device" }, { "cloud", "In cloud" }, { "finished", "Finished" } }
-- order for books:list, pill, the header's words
local SORTS = { { "added", "Recent", "Recently added" }, { "title", "Title", "By title" },
    { "author", "Author", "By author" } }

local EMPTY = {
    all = "Your library is empty. Books you add in BookOrbit show up here after a sync.",
    reading = "You aren't reading anything right now.",
    device = "No books on this device yet. Open one to download it.",
    cloud = "Every book in your library is on this device.",
    finished = "Books you mark as finished are kept here.",
    lists = "You have no collections or series. Collections you make in BookOrbit show up here after a sync.",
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

local function count(n) return n == 1 and "1 book" or n .. " books" end

function Library:heading() return "Library" end
function Library:subtitle()
    local total = count(#app.books:list())
    return self.prefs.mode == "lists" and total or total .. " · " .. named(SORTS, self.prefs.sort)[3]
end

--- One of several choices, in a sheet. label(option) names a row.
function Library:pick(what, title, options, label)
    kit.sheet(function(width, sheet)
        local rows = kit.col{ kit.text(title, "strong"), kit.v("s") }
        for _, option in ipairs(options) do
            table.insert(rows, kit.choice(width, label(option), option[1] == self.prefs[what], function()
                sheet:onClose()
                self:choose(what, option[1])
            end))
        end
        return rows
    end)
end

function Library:controls(width)
    local prefs = self.prefs
    local left = kit.row{ kit.segment({ { "books", "Books" }, { "lists", "Lists" } }, prefs.mode,
        function(mode) self:choose("mode", mode) end) }
    if prefs.mode == "lists" then return kit.spread(width, left, kit.h(0)) end
    local function counted(option)
        return option[2] .. " " .. #app.books:list{ filter = option[1] ~= "all" and option[1] or nil }
    end
    local filter = named(FILTERS, prefs.filter)
    table.insert(left, kit.h("s"))
    table.insert(left, kit.pill(filter[1] == "all" and counted(filter) or filter[2], function()
        self:pick("filter", "Show", FILTERS, counted)
    end, { chevron = true, on = prefs.filter ~= "all" }))
    return kit.spread(width, left, kit.row{
        kit.pill(named(SORTS, prefs.sort)[2], function()
            self:pick("sort", "Sort by", SORTS, function(option) return option[3] end)
        end, { chevron = true }),
        kit.h("s"),
        kit.segment({ { "list", icon = "list" }, { "grid", icon = "grid" } }, prefs.view,
            function(view) self:choose("view", view) end),
    })
end

local function status(book)
    if book.finished then return "Finished" end
    if book.is_new then return "New" end
    if book.percent > 0 then return math.floor(book.percent * 100 + 0.5) .. "%" end
end

local function open(book) return function() app:open(book) end end
local function menu(book) return function() require("apps/margin/screens/book").menu(book) end end

function Library:grid(books, width, height)
    local cell_w, cell_h = math.floor(width / COLUMNS), math.floor(height / ROWS)
    local caption_w = cell_w - theme.gap.m
    local function caption(book)
        return kit.col{
            align = "center",
            kit.text(book.title, "caption", { width = caption_w }),
            kit.text((book.authors or {})[1] or "", "small", { width = caption_w }),
        }
    end
    local cover_h = cell_h - caption(books[1]):getSize().h - theme.gap.s - theme.gap.m
    local cover_w = math.floor(cover_h / 1.5)
    local grid = kit.col{}
    for first = 1, #books, COLUMNS do
        local row = kit.row{ align = "top" }
        for i = first, math.min(#books, first + COLUMNS - 1) do
            local book = books[i]
            local cover = kit.cover(book, app.books:coverPath(book), cover_w, cover_h)
            local mark = not book.path and "Not downloaded" or book.is_new and "New"
            local dimen = Geom:new{ w = cell_w, h = cover_h }
            local art = OverlapGroup:new{ dimen = dimen, CenterContainer:new{ dimen = dimen:copy(), cover } }
            if mark then
                table.insert(art, BottomContainer:new{ dimen = Geom:new{ w = cell_w, h = cover_h - theme.gap.s },
                    kit.pill(mark, nil, { style = "small", height = theme.u(24) }) })
            end
            table.insert(row, kit.tap(kit.col{
                align = "center",
                art,
                kit.v("s"),
                caption(book),
                kit.v("m"),
            }, open(book), menu(book)))
        end
        table.insert(grid, row)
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
            mark = not book.path and "download",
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

local function empty(text, width, height)
    return kit.col{ kit.v(math.floor(height * 0.25)), kit.para(text, "body", width, { align = "center" }) }
end

function Library:build(width, height)
    local head = kit.v("s")
    if self.tab then
        head = kit.col{ self:controls(width), kit.v("m") }
        if self.prefs.mode == "lists" then
            height = height - head:getSize().h
            local lists, n = self:lists(width, height)
            return kit.col{ head, n > 0 and lists or empty(EMPTY.lists, width, height) }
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
        local text = EMPTY[filter]
        if self.q then text = "Nothing in your library matches " .. self.title .. ". You can request it in the Store."
        elseif self.title then text = "There are no books here."
        elseif filter == "all" and app.syncing then text = "Getting your library" end
        return kit.col{ head, empty(text, width, height) }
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
