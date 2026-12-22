local Library = require("apps/margin/screens/library")
local app = require("apps/margin/app")
local kit = require("apps/margin/kit")
local system = require("apps/margin/system")
local theme = require("apps/margin/theme")

local Home = kit.Screen:extend{ tab = "home", shelf = "recent" }

local SHELF = 4

function Home:heading()
    local hour = tonumber(os.date("%H"))
    local greeting = hour < 5 and "Good night" or hour < 12 and "Good morning" or hour < 18 and "Good afternoon" or "Good evening"
    local name = app.service.store:ns("account").name
    return name and greeting .. ", " .. name:match("^%S+") or greeting
end

function Home:subtitle()
    if app.syncing then return kit.today() .. " · Syncing" end
    if app.sync_error then return kit.today() .. " · Not synced" end
    return kit.today()
end

local function details(book) app:push(require("apps/margin/screens/book"):new{ book = book }) end

local function timeLeft(minutes)
    if minutes < 60 then return minutes .. "m left" end
    return string.format("%dh %dm left", math.floor(minutes / 60), minutes % 60)
end

--- The current book, as tall as `height`.
local function hero(book, width, height)
    local cover_w = math.floor(height / 1.5)
    local text_w = width - cover_w - theme.gap.l
    local minutes = tonumber(book.minutes_left)
    local left = minutes and minutes >= 1 and kit.text(timeLeft(minutes), "small", { color = theme.secondary }) or kit.h(0)
    local percent = kit.text((book.chapter and ", " or "") .. math.floor(book.percent * 100 + 0.5) .. "%", "small")
    local chapter = kit.text(book.chapter or "", "small", { width = text_w - left:getSize().w - percent:getSize().w - theme.gap.m })
    local bottom = kit.col{
        kit.progress(text_w, book.percent),
        kit.v("s"),
        kit.spread(text_w, kit.row{ chapter, percent }, left),
        kit.v("s"),
        kit.button("Resume", function() app:open(book) end, nil, "play"),
    }
    local top = kit.col{
        kit.text("Continue reading", "small", { color = theme.secondary }),
        kit.v("xs"),
        kit.para(book.title, "book_l", text_w, { lines = height > theme.u(230) and 3 or 2, leading = 0.1 }),
        kit.v("xs"),
        kit.text((book.authors or {})[1] or "", "body", { width = text_w }),
    }
    return kit.tap(kit.row{
        align = "top",
        kit.cover(book, app.books:coverPath(book), cover_w, height),
        kit.h("l"),
        kit.fill(height, top, bottom),
    }, function() app:open(book) end, function() details(book) end)
end

--- What only the reader can set up, until it is done or waved away. Settings keeps the full list.
function Home:deviceCard(width)
    local setup = app.service.store:ns("setup")
    if setup.card_dismissed or system.isDefaultHome() and setup.gestures then return kit.v(0) end
    local pad, line = theme.gap.m, theme.u(1)
    local inner = width - 2 * (pad + line)
    local buttons = kit.row{
        kit.target(kit.text("Not now", "body"), function()
            setup.card_dismissed = true
            app.service.store:markDirty()
            app.service.store:save()
            self:update()
        end),
        kit.h("m"),
        kit.pill("Set up", function() app:push(require("apps/margin/screens/checklist"):new{}) end),
    }
    local text_w = inner - buttons:getSize().w - pad
    return kit.col{
        kit.outline(kit.spread(inner, kit.col{
            kit.text("Finish setting up this device", "strong", { width = text_w }),
            kit.text("For the Home button and swipes", "small", { width = text_w, color = theme.secondary }),
        }, buttons), { pad_h = pad, pad_v = theme.gap.xs }),
        kit.v("m"),
    }
end

function Home:build(width, height)
    local reading = app.books:list{ filter = "reading" }[1]
    local shelves = { recent = {}, want = {} }
    for _, book in ipairs(app.books:list{ sort = "added" }) do
        if book ~= reading then
            table.insert(shelves.recent, book)
            if book.readStatus == "want_to_read" then table.insert(shelves.want, book) end
        end
    end
    if not reading and #shelves.recent == 0 then return Library.vacant(width, height) end

    local books = { unpack(shelves[self.shelf], 1, SHELF) }
    local gap = theme.gap.m
    local w = math.floor((width - (SHELF - 1) * gap) / SHELF)
    local h = math.floor(w * 1.5)
    -- Both shelves are as tall, so nothing moves when they change.
    local row = kit.row{ align = "top", kit.v(kit.book({ title = "" }, nil, w, h, kit.text("New", "small_strong")):getSize().h) }
    for i, book in ipairs(books) do
        if i > 1 then table.insert(row, kit.h(gap)) end
        table.insert(row, kit.tap(kit.book(book, app.books:coverPath(book), w, h,
            book.is_new and kit.text("New", "small_strong", { color = theme.blue }) or nil),
            function() app:open(book) end, function() details(book) end))
    end
    if #books == 0 then
        table.insert(row, kit.para(self.shelf == "want" and "Books you mark as want to read in BookOrbit show up here after a sync."
            or "New books in your library show up here after a sync.", "prose", width, { color = theme.secondary }))
    end

    local all = #books == 0 and kit.h(0) or kit.target(kit.row{ kit.text("See all", "body"), kit.h("xs"), kit.icon("forward", theme.u(14)) }, function()
        if self.shelf == "recent" then return app:go("library", { scope = "all", sort = "added" }) end
        Library.open("Want to read", { books = function() return shelves.want end })
    end, nil, "right")
    local foot = kit.col{
        self:deviceCard(width),
        kit.spread(width, kit.segment({ { "recent", "Recently added" }, { "want", "Want to read" } }, self.shelf, function(shelf)
            self.shelf = shelf
            self:update()
        end), all),
        kit.v("s"),
        row,
    }
    local room = height - foot:getSize().h - theme.gap.s - theme.gap.m
    local hero_h = math.min(room, math.floor(width * 0.5))
    app.books:fetchCovers({ reading or books[1], unpack(books) }, function() self:update() end)
    return kit.col{
        kit.v("s"),
        reading and hero(reading, width, hero_h) or kit.empty(width, hero_h, "Nobody is reading. Except the potato.", {
            note = "Pick a book and it waits for you here.",
        }),
        kit.v(math.min(theme.gap.l, room - hero_h + theme.gap.m)),
        foot,
    }
end

return Home
