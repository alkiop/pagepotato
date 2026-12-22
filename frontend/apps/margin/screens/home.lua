local app = require("apps/margin/app")
local kit = require("apps/margin/kit")
local theme = require("apps/margin/theme")

local Home = kit.Screen:extend{ tab = "home" }

local SHELF = 6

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

local function hero(book, width)
    local cover_w = math.floor(width * 0.23)
    local text_w = width - cover_w - theme.gap.l
    local facts = {}
    if book.chapter then table.insert(facts, book.chapter) end
    table.insert(facts, math.floor(book.percent * 100 + 0.5) .. "%")
    local minutes = tonumber(book.minutes_left)
    if minutes then table.insert(facts, timeLeft(minutes)) end
    return kit.tap(kit.row{
        kit.cover(book, app.books:coverPath(book), cover_w, math.floor(cover_w * 1.5)),
        kit.h("l"),
        kit.col{
            kit.text("Continue reading", "small"),
            kit.v("xs"),
            kit.para(book.title, "book_l", text_w, { lines = 2, leading = 0.1 }),
            kit.v("xs"),
            kit.text((book.authors or {})[1] or "", "body", { width = text_w }),
            kit.v("s"),
            kit.progress(text_w, book.percent),
            kit.v("s"),
            kit.text(table.concat(facts, " · "), "small", { width = text_w }),
            kit.v("s"),
            kit.button("Resume", function() app:open(book) end, nil, "play"),
        },
    }, function() app:open(book) end, function() details(book) end)
end

--- One row of small covers with one-line bold captions.
local function shelf(books, width)
    local gap = theme.u(13)
    local w = math.floor((width - (SHELF - 1) * gap) / SHELF)
    local row = kit.row{ align = "top" }
    for i = 1, math.min(SHELF, #books) do
        local book = books[i]
        if i > 1 then table.insert(row, kit.h(gap)) end
        table.insert(row, kit.tap(kit.col{
            kit.cover(book, app.books:coverPath(book), w, math.floor(w * 1.5)),
            kit.v("xs"),
            kit.text(book.title, "caption", { width = w }),
            book.is_new and kit.text("New", "small", { color = theme.blue }) or kit.v(0),
        }, function() app:open(book) end, function() details(book) end))
    end
    return row
end

function Home:build(width, height)
    local reading = app.books:list{ filter = "reading" }[1]
    local recent, want, shown = {}, {}, { reading }
    for _, book in ipairs(app.books:list{ sort = "added" }) do
        if book ~= reading then
            table.insert(book.readStatus == "want_to_read" and #recent >= SHELF and want or recent, book)
        end
    end
    -- A book can be on both shelves only when there's nothing else to want.
    if #want == 0 then
        for _, book in ipairs(recent) do if book.readStatus == "want_to_read" then table.insert(want, book) end end
    end

    if not reading and #recent == 0 then
        return kit.col{ kit.v(math.floor(height * 0.3)), kit.para(app.syncing and "Getting your library" or
            "Your library is empty. Books you add in BookOrbit show up here after a sync.", "prose", width) }
    end

    local line = theme.u(1)
    local content = kit.col{ kit.v("s") }
    if reading then
        table.insert(content, hero(reading, width))
        table.insert(content, kit.v("m"))
        table.insert(content, kit.rule(width, theme.secondary, line))
    end
    local function section(label, books, action, on_tap)
        table.insert(content, kit.v("s"))
        table.insert(content, kit.section(width, label, action, on_tap))
        table.insert(content, shelf(books, width))
        for i = 1, math.min(SHELF, #books) do table.insert(shown, books[i]) end
    end
    if #recent > 0 then
        section("Recently added", recent, "See all", function() app:go("library", { scope = "all", sort = "added" }) end)
    end
    if #want > 0 then
        table.insert(content, kit.v("m"))
        table.insert(content, kit.rule(width, theme.secondary, line))
        section("Want to read", want)
    end
    app.books:fetchCovers(shown, function() self:update() end)
    return content
end

return Home
