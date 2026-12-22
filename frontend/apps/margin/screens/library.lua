--[[--
The library, and with `title` set a pushed page of it: one collection (ids), one
series, or what a search found (q).
]]

local Geom = require("ui/geometry")
local LeftContainer = require("ui/widget/container/leftcontainer")
local app = require("apps/margin/app")
local book_actions = require("apps/margin/screens/book")
local kit = require("apps/margin/kit")
local theme = require("apps/margin/theme")

local Library = kit.Screen:extend{ tab = "library", page = 1 }

local COLUMNS, ROWS, LIST_ROWS = 4, 3, 8

local SCOPES = {
    { "all", "All" }, { "device", "On device" }, { "finished", "Finished" },
    { "collections", "Collections" }, { "series", "Series" },
}
local SORTS = { { "recent", "Recent" }, { "title", "Title" }, { "author", "Author" } }

local EMPTY = {
    all = "Your library is empty. Books you add in BookOrbit show up here after a sync.",
    device = "No books on this device yet. Open one from All to download it.",
    finished = "Books you mark as finished are kept here.",
    collections = "You have no collections. Make one in BookOrbit and it shows up here after a sync.",
    series = "None of your books belong to a series.",
}

function Library:setup()
    self.prefs = G_reader_settings:readSetting("margin_library", { view = "grid", sort = "recent", scope = "all" })
end

--- Changes one remembered choice and starts again at the first page.
function Library:choose(what, value)
    self.prefs[what], self.page = value, 1
    G_reader_settings:flush()
    self:update()
end

function Library:turn(step)
    local page = math.max(1, math.min(self.pages, self.page + step))
    if page ~= self.page then
        self.page = page
        self:update()
    end
end

local function open(title, args)
    args.title, args.tab, args.live = title, false, true
    app:push(Library:new(args))
end

function Library:titleLine(width)
    local other = self.prefs.view == "grid" and "list" or "grid"
    return kit.spread(width, kit.text("Library", "title"), kit.row{
        kit.target(kit.icon("search"), function()
            kit.prompt({ hint = "Title, author or series", action = "Search" }, function(q)
                open("“" .. q .. "”", { q = q })
            end)
        end),
        kit.h("m"),
        kit.target(kit.icon(other), function() self:choose("view", other) end, nil, "right"),
    }, theme.u(72))
end

function Library:scopeLine(width)
    local scopes = kit.row{}
    for i, scope in ipairs(SCOPES) do
        local on = scope[1] == self.prefs.scope
        local text = kit.text(scope[2], on and "strong" or "body", { color = on and theme.black or theme.secondary })
        table.insert(scopes, kit.target(text, function()
            if not on then self:choose("scope", scope[1]) end
        end, text:getSize().w + (i < #SCOPES and theme.gap.m or 0), "left"))
    end
    local sort = kit.h(0)
    if self.prefs.scope ~= "collections" and self.prefs.scope ~= "series" then
        local label
        for _, option in ipairs(SORTS) do if option[1] == self.prefs.sort then label = option[2] end end
        sort = kit.target(kit.text(label, "body", { color = theme.secondary }), function() self:sortSheet() end, nil, "right")
    end
    return kit.spread(width, scopes, sort)
end

function Library:sortSheet()
    kit.sheet(function(width, sheet)
        local rows = kit.col{ kit.text("Sort by", "strong"), kit.v("s") }
        for _, option in ipairs(SORTS) do
            table.insert(rows, kit.item(width, option[2], option[1] == self.prefs.sort and kit.icon("check") or nil, function()
                sheet:onClose()
                self:choose("sort", option[1])
            end))
        end
        return rows
    end)
end

local function status(book)
    if book.finished then return "Finished" end
    if book.is_new then return "New" end
    if book.percent > 0 then return math.floor(book.percent * 100 + 0.5) .. "%" end
end

local function details(book) return function() book_actions.menu(book) end end

function Library:grid(books, width, height)
    local caption_h = kit.text("A", "small"):getSize().h
    local row_h = math.floor(height / ROWS)
    local cover_h = row_h - caption_h - theme.gap.s - theme.gap.m
    local w = math.min(math.floor(cover_h / 1.5), math.floor((width - (COLUMNS - 1) * theme.gap.m) / COLUMNS))
    local gap = math.floor((width - COLUMNS * w) / (COLUMNS - 1))
    local rows = kit.col{}
    for first = 1, #books, COLUMNS do
        local row = kit.row{ align = "top" }
        for i = first, math.min(#books, first + COLUMNS - 1) do
            local book = books[i]
            if i > first then table.insert(row, kit.h(gap)) end
            table.insert(row, kit.tap(kit.col{
                kit.cover(book, app.books:coverPath(book), w, cover_h),
                kit.v("s"),
                kit.marked(not book.path and "download", (self.title or self.prefs.scope ~= "finished") and status(book) or "", w),
                kit.v("m"),
            }, function() app:open(book) end, details(book)))
        end
        table.insert(rows, row)
    end
    return rows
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
            right = (self.title or self.prefs.scope ~= "finished") and status(book) or nil,
        }, function() app:open(book) end, details(book)))
    end
    return rows
end

--- Collections or series: a name and how many books.
local function groupRows(groups, width, row_h)
    local rows = kit.col{}
    for _, group in ipairs(groups) do
        table.insert(rows, kit.tap(kit.col{
            kit.spread(width, kit.text(group.title, "book_m", { width = math.floor(width * 0.75) }),
                kit.text(group.count == 1 and "1 book" or group.count .. " books", "small", { color = theme.secondary }),
                row_h - theme.hairline),
            kit.rule(width),
        }, function()
            open(group.title, group.series and { series = group.series } or { ids = group.ids })
        end))
    end
    return rows
end

function Library:build(width, height)
    local scope = self.title and "all" or self.prefs.scope
    local head = self.title and kit.v("s") or kit.col{ self:titleLine(width), self:scopeLine(width), kit.v("m") }
    local content = kit.col{ head }
    height = height - head:getSize().h - theme.touch -- the pager

    local items, per_page, draw
    if scope == "collections" or scope == "series" then
        items = app.books[scope](app.books)
        per_page = LIST_ROWS
        draw = function(shown) return groupRows(shown, width, math.floor(height / LIST_ROWS)) end
    else
        items = app.books:list{
            filter = scope ~= "all" and scope or nil, sort = self.series and "series" or self.prefs.sort,
            q = self.q, ids = self.ids, series = self.series,
        }
        local view = self.prefs.view
        per_page = view == "grid" and COLUMNS * ROWS or LIST_ROWS
        draw = function(shown)
            app.books:fetchCovers(shown, function() self:update() end)
            return self[view](self, shown, width, height)
        end
    end

    self.pages = math.max(1, math.ceil(#items / per_page))
    self.page = math.min(self.page, self.pages)
    if #items > 0 then
        table.insert(content, LeftContainer:new{
            dimen = Geom:new{ w = width, h = height },
            require("ui/widget/container/topcontainer"):new{
                dimen = Geom:new{ w = width, h = height },
                draw{ unpack(items, (self.page - 1) * per_page + 1, self.page * per_page) },
            },
        })
        table.insert(content, kit.pager(width, self.page, self.pages, function(step) self:turn(step) end))
    else
        local text = EMPTY[scope]
        if self.q then text = "Nothing in your library matches " .. self.title .. "."
        elseif self.title then text = "This collection is empty."
        elseif scope == "all" and app.syncing then text = "Getting your library" end
        table.insert(content, kit.v(math.floor(height * 0.25)))
        table.insert(content, kit.para(text, "prose", width))
    end
    return content
end

return Library
