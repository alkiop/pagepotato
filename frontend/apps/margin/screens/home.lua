local Device = require("device")
local NetworkMgr = require("ui/network/manager")
local UIManager = require("ui/uimanager")
local app = require("apps/margin/app")
local kit = require("apps/margin/kit")
local theme = require("apps/margin/theme")
local datetime = require("datetime")

local Home = kit.Screen:extend{ tab = "home" }

local ROW = 4

function Home:setup()
    self.tick = function()
        UIManager:setDirty(self, function() return "ui", self.status.dimen end)
        self:layout()
        self:scheduleTick()
    end
    self:scheduleTick()
end

function Home:scheduleTick()
    UIManager:scheduleIn(61 - tonumber(os.date("%S")), self.tick)
end

function Home:onCloseWidget() UIManager:unschedule(self.tick) end

local function syncText()
    if app.syncing then return "Syncing" end
    if app.sync_error then return "Not synced" end
    local at = app.service.store:ns("sync").last_sync_at
    if not at then return "Not synced yet" end
    local minutes = math.floor((os.time() - at) / 60)
    if minutes < 1 then return "Synced just now" end
    if minutes < 60 then return "Synced " .. minutes .. " min ago" end
    if os.date("%x", at) == os.date("%x") then return "Synced at " .. datetime.secondsToHour(at, G_reader_settings:isTrue("twelve_hour_clock")) end
    return "Synced " .. os.date("%d %b", at)
end

function Home:statusLine(width)
    local gray = { color = theme.secondary }
    local right = kit.row{
        kit.tap(kit.row{
            kit.text(syncText(), "small", gray), kit.h("s"), kit.icon("sync", theme.u(17)),
        }, function()
            if app.sync_error then kit.ask(app.explain(app.sync_error), { { "Close" }, { "Try again", function() app:sync("manual") end } })
            else app:sync("manual") end
        end),
        kit.h("m"),
        kit.icon(NetworkMgr:isConnected() and "wifi" or "wifi-off", theme.u(17)),
        kit.h("m"),
        kit.text(Device:getPowerDevice():getCapacity() .. "%", "small", gray),
    }
    local clock = datetime.secondsToHour(os.time(), G_reader_settings:isTrue("twelve_hour_clock"))
    self.status = kit.spread(width, kit.text(clock, "small", gray), right, theme.u(48))
    return self.status
end

function Home:hero(book, width)
    local cover_w = math.floor(width * 0.42)
    local cover_h = math.floor(cover_w * 1.5)
    local text_w = width - cover_w - theme.gap.l
    local top = kit.col{
        kit.para(book.title, "book_l", text_w, { lines = 4, leading = 0.15 }),
        kit.v("s"),
        kit.para(table.concat(book.authors or {}, ", "), "body", text_w, { lines = 2, color = theme.secondary }),
    }
    local bottom = kit.col{}
    if book.chapter then
        table.insert(bottom, kit.para(book.chapter, "small", text_w, { lines = 2 }))
        table.insert(bottom, kit.v("xs"))
    end
    local minutes = tonumber(book.minutes_left)
    if minutes then
        table.insert(bottom, kit.text(minutes < 1 and "Less than a minute left in chapter"
            or minutes .. " min left in chapter", "small", { color = theme.secondary, width = text_w }))
        table.insert(bottom, kit.v("m"))
    end
    table.insert(bottom, kit.progress(text_w, book.percent))
    table.insert(bottom, kit.v("s"))
    table.insert(bottom, kit.text(math.floor(book.percent * 100 + 0.5) .. "%", "small", { color = theme.secondary }))

    local filler = math.max(0, cover_h - top:getSize().h - bottom:getSize().h)
    return kit.tap(kit.row{
        align = "top",
        kit.cover(book, app.books:coverPath(book), cover_w, cover_h),
        kit.h("l"),
        kit.col{ top, kit.v(filler), bottom },
    }, function() app:open(book) end, function() app:push(require("apps/margin/screens/book"):new{ book = book }) end)
end

--- One row of covers with one-line captions.
function Home:shelf(books, width)
    local gap = theme.gap.l
    local w = math.floor((width - (ROW - 1) * gap) / ROW)
    local row = kit.row{ align = "top" }
    for i, book in ipairs(books) do
        if i > 1 then table.insert(row, kit.h(gap)) end
        table.insert(row, kit.tap(kit.col{
            kit.cover(book, app.books:coverPath(book), w, math.floor(w * 1.5)),
            kit.v("s"),
            kit.text(book.title, "small", { width = w }),
            kit.text(book.is_new and "New" or (book.authors or {})[1] or "", "small", { width = w, color = theme.secondary }),
        }, function() app:push(require("apps/margin/screens/book"):new{ book = book }) end))
    end
    return row
end

function Home:build(width, height)
    local hero = app.books:list{ filter = "reading" }[1]
    local recent = {}
    for _, book in ipairs(app.books:list{ sort = "added" }) do
        if #recent < (hero and ROW or 2 * ROW) and book ~= hero then table.insert(recent, book) end
    end
    local wanted = { hero }
    for _, book in ipairs(recent) do table.insert(wanted, book) end
    app.books:fetchCovers(wanted, function() self:update() end)

    local content = kit.col{ self:statusLine(width), kit.v("s") }
    if hero then
        table.insert(content, self:hero(hero, width))
        table.insert(content, kit.v("xl"))
    end
    if #recent > 0 then
        table.insert(content, kit.text("Recently added", "strong"))
        table.insert(content, kit.v("m"))
        table.insert(content, self:shelf({ unpack(recent, 1, ROW) }, width))
        if #recent > ROW then
            table.insert(content, kit.v("l"))
            table.insert(content, self:shelf({ unpack(recent, ROW + 1) }, width))
        end
    elseif not hero then
        table.insert(content, kit.v(math.floor(height * 0.3)))
        table.insert(content, kit.para(app.syncing and "Getting your library" or
            "Your library is empty. Books you add in BookOrbit show up here after a sync.", "prose", width))
    end
    return content
end

return Home
