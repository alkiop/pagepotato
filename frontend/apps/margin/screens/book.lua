local Geom = require("ui/geometry")
local TextBoxWidget = require("ui/widget/textboxwidget")
local UIManager = require("ui/uimanager")
local app = require("apps/margin/app")
local kit = require("apps/margin/kit")
local theme = require("apps/margin/theme")

local Book = kit.Screen:extend{ title = "", live = true, page = 1 }

---------------------------------------------------------------------------
-- What can be done to a book, here and from a long press in the library
---------------------------------------------------------------------------

local function toggleFinished(book)
    local ok, err = app.books:setFinished(book.id, not book.finished)
    app:refresh()
    if not ok then kit.ask(app.explain(err), { { "OK" } }) end
end

local function removeDownload(book)
    kit.ask("Remove this book from the device? It stays in your library, and so does your place in it.", {
        { "Cancel" },
        { "Remove", function()
            local ok, err = app.books:removeDownload(book.id)
            app:refresh()
            if not ok then kit.ask(app.explain(err), { { "OK" } }) end
        end },
    })
end

local function finishedLabel(book) return book.finished and "Mark unread" or "Mark finished" end

function Book.menu(book)
    kit.sheet(function(width, sheet)
        local rows = kit.col{ kit.text(book.title, "book_m", { width = width }), kit.v("s") }
        local function action(label, fn)
            table.insert(rows, kit.item(width, label, nil, function()
                sheet:onClose()
                fn(book)
            end))
        end
        action("Book details", function() app:push(Book:new{ book = book }) end)
        action(finishedLabel(book), toggleFinished)
        if book.path then action("Remove download", removeDownload) end
        return rows
    end)
end

---------------------------------------------------------------------------
-- The page
---------------------------------------------------------------------------

function Book:setup()
    if app.books:description(self.book.id) or not app.books:reachable() then return end
    self.fetch = function()
        self.fetch = nil
        app.books:fetchDescription(self.book.id)
        self:update()
    end
    UIManager:scheduleIn(0.2, self.fetch)
end

function Book:onCloseWidget()
    if self.fetch then UIManager:unschedule(self.fetch) end
end

function Book:turn(step)
    local page = math.max(1, math.min(self.pages, self.page + step))
    if page ~= self.page then
        self.page = page
        self:update()
    end
end

function Book:head(book, width)
    local cover_w = math.floor(width * 0.36)
    local cover_h = math.floor(cover_w * 1.5)
    local text_w = width - cover_w - theme.gap.l
    local gray = { lines = 2, color = theme.secondary }
    local top = kit.col{
        kit.para(book.title, "book_l", text_w, { lines = 6, leading = 0.15 }),
        kit.v("s"),
    }
    if book.authors and book.authors[1] then
        table.insert(top, kit.para(table.concat(book.authors, ", "), "body", text_w, gray))
    end
    if type(book.seriesName) == "string" then
        table.insert(top, kit.v("s"))
        table.insert(top, kit.para(book.seriesName .. (book.seriesIndex and ", book " .. book.seriesIndex or ""), "small", text_w, gray))
    end

    local bottom = kit.col{}
    if book.finished then
        table.insert(bottom, kit.text("Finished", "small", { color = theme.secondary }))
        table.insert(bottom, kit.v("m"))
    elseif book.percent > 0 then
        table.insert(bottom, kit.text(math.floor(book.percent * 100 + 0.5) .. "% read", "small", { color = theme.secondary }))
        table.insert(bottom, kit.v("s"))
        table.insert(bottom, kit.progress(text_w, book.percent))
        table.insert(bottom, kit.v("m"))
    end
    table.insert(bottom, book.path and kit.button(book.percent > 0 and not book.finished and "Resume" or "Read", function() app:open(book) end, nil, "play")
        or kit.button("Download", function()
            app:download(book)
            app:refresh()
        end))

    local filler = math.max(theme.gap.s, cover_h - top:getSize().h - bottom:getSize().h)
    return kit.row{
        align = "top",
        kit.cover(book, app.books:coverPath(book), cover_w, cover_h),
        kit.h("l"),
        kit.col{ top, kit.v(filler), bottom },
    }
end

function Book:build(width, height)
    local book = app.books:get(self.book.id) or self.book
    self.book = book
    app.books:fetchCovers({ book }, function() self:update() end)

    local head = self:head(book, width)
    local actions = kit.row{ kit.pill(finishedLabel(book), function() toggleFinished(book) end) }
    if book.path then
        table.insert(actions, kit.h("s"))
        table.insert(actions, kit.pill("Remove download", function() removeDownload(book) end))
    end

    local room = height - head:getSize().h - theme.gap.l - theme.touch - actions:getSize().h - theme.gap.m
    local text = app.books:description(book.id)
    local gray = not text or text == ""
    if text == "" then text = "BookOrbit has no description for this book."
    elseif not text then text = self.fetch and "" or "The description shows up here once your library can be reached." end
    local box = TextBoxWidget:new{
        text = text, face = kit.face("prose"), width = width, height = room, line_height = 0.35,
        fgcolor = gray and theme.secondary or theme.black, auto_para_direction = true,
    }
    self.pages = math.max(1, math.ceil(#box.vertical_string_list / box.lines_per_page))
    self.page = math.min(self.page, self.pages)
    for _ = 2, self.page do box:scrollDown() end

    return kit.col{
        head,
        kit.v("l"),
        require("ui/widget/container/topcontainer"):new{ dimen = Geom:new{ w = width, h = room }, box },
        kit.pager(width, self.page, self.pages, function(step) self:turn(step) end),
        actions,
    }
end

return Book
