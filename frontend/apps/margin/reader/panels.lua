--[[-- Everything that comes up over the page. Each function takes the Reader. ]]

local CenterContainer = require("ui/widget/container/centercontainer")
local Defaults = require("apps/margin/reader/defaults")
local Device = require("device")
local Event = require("ui/event")
local Font = require("ui/font")
local Format = require("apps/margin/reader/format")
local FrameContainer = require("ui/widget/container/framecontainer")
local Geom = require("ui/geometry")
local GestureRange = require("ui/gesturerange")
local InputContainer = require("ui/widget/container/inputcontainer")
local Layer = require("apps/margin/reader/layer")
local TextWidget = require("ui/widget/textwidget")
local TextBoxWidget = require("ui/widget/textboxwidget")
local UIManager = require("ui/uimanager")
local hooks = require("apps/margin/hooks")
local kit = require("apps/margin/kit")
local theme = require("apps/margin/theme")
local util = require("util")

local panels = {}

local function app() return require("apps/margin/app") end

---------------------------------------------------------------------------
-- Tapping the page: the toolbar and where you are
---------------------------------------------------------------------------

--- The whole book as a line, blue as far as it is read, with a tick per chapter.
-- A tap or a drag goes there.
local Scrubber = InputContainer:extend{}

function Scrubber:init()
    self.dimen = Geom:new{ w = self.width, h = theme.touch }
    local function range() return self.dimen end
    for _, ges in ipairs({ "tap", "swipe", "pan_release" }) do
        self.ges_events["Set_" .. ges] = { GestureRange:new{ ges = ges, range = range }, event = "SetFrom" }
    end
end
function Scrubber:getSize() return self.dimen end
function Scrubber:paintTo(bb, x, y)
    self.dimen.x, self.dimen.y = x, y
    local line, knob = theme.u(3), theme.u(18)
    local mid = y + math.floor(self.dimen.h / 2)
    local at = math.floor((self.width - knob) * self.fraction)
    local top = mid - math.floor(line / 2)
    bb:paintRect(x, top, self.width, line, theme.border)
    bb:paintRectRGB32(x, top, at, line, theme.blue)
    for _, tick in ipairs(self.ticks) do
        bb:paintRect(x + math.floor((self.width - line) * tick), mid + theme.u(7), theme.u(1), theme.u(6), theme.secondary)
    end
    bb:paintRoundedRectRGB32(x + at, mid - math.floor(knob / 2), knob, knob, theme.blue, math.floor(knob / 2))
end
function Scrubber:onSetFrom(_, ges)
    local pos = ges.end_pos or ges.pos
    self.on_set(math.max(0, math.min(1, (pos.x - self.dimen.x) / self.width)))
    return true
end

local function chapterTicks(reader)
    local ticks, pages, out = reader.ui.toc:getTocTicksFlattened(), reader:pageCount(), {}
    if #ticks > 60 then return out end -- a comb, not a guide
    for i, page in ipairs(ticks) do out[i] = (page - 1) / pages end
    return out
end

--- One row of icons with their words: Home at the left margin, the rest up to the right one.
local function toolbar(reader, layer, width)
    local cell = theme.u(82)
    local function leaving(fn) return function() layer:onClose(); fn(reader) end end
    local aa = kit.text("Aa", "toolbar")
    local marked = reader.ui.bookmark:isPageBookmarked()
    local tools = kit.row{
        kit.action(nil, "Text", leaving(panels.type), { width = cell, mark = aa }),
        kit.action("contents", "Contents", leaving(panels.contents), { width = cell }),
        kit.action("notes", "Notes", leaving(panels.notes), { width = cell }),
        kit.action("search", "Search", leaving(panels.search), { width = cell }),
        kit.action(marked and "bookmark-on" or "bookmark", marked and "Marked" or "Bookmark", function()
            reader.ui.bookmark:onToggleBookmark()
            layer:update()
        end, { width = cell }),
    }
    -- Cells are wider than their words; the outer words still end on the margins.
    -- Holding Home is the hidden way to KOReader's own menus (hooks.lua).
    local home = kit.action("tab-home", "Home", function() layer:onClose(); reader:leave() end, { width = cell, on_hold = function()
        if not hooks.escapeEnabled() then return end
        layer:onClose()
        kit.prompt({ hint = "PIN", action = "OK", secret = true }, function(pin) hooks.escape(pin, reader.ui) end)
    end })
    local function slack(word) return math.floor((cell - kit.text(word, "small"):getSize().w) / 2) end
    local left, right = theme.margin - slack("Home"), theme.margin - slack("Bookmark")
    return kit.col{
        kit.v(theme.top - theme.gap.s), -- the actions bring the rest
        kit.row{ kit.h(left), home, kit.h(width - left - right - cell - tools:getSize().w), tools, kit.h(right) },
        kit.v("xs"),
    }
end

--- Where you are, and the way back after a jump.
local function placeBar(reader, layer, width)
    local from = reader:cameFrom()
    local page, percent = "Page " .. reader:currentPage() .. " of " .. reader:pageCount(), Format.percent(reader:percent())
    local chapter = reader:chapter() -- none on a cover, or in a book without contents
    local time = kit.text(chapter and reader:timeLeft() or "", "small", { color = theme.secondary })
    local left = from and kit.target(kit.row{
        kit.icon("back", theme.u(14)), kit.h("xs"), kit.text("Back to page " .. from, "small", { color = theme.blue }),
    }, function() reader:goBack(); layer:update() end, nil, "left")
        or kit.text(page, "small")
    return kit.col{
        kit.spread(width, kit.text(chapter or reader.ui.doc_props.display_title, "strong",
            { width = width - time:getSize().w - theme.gap.l }), time),
        kit.v("s"),
        Scrubber:new{
            width = width, fraction = reader:percent(), ticks = chapterTicks(reader),
            on_set = function(fraction)
                reader:go("GotoPage", math.max(1, math.min(reader:pageCount(), math.floor(fraction * reader:pageCount() + 0.5))))
                layer:update()
            end,
        },
        kit.spread(width, left, kit.text(from and page .. " \u{00B7} " .. percent or percent, "small"), theme.touch),
    }
end

function panels.overlay(reader)
    Layer.show(reader.ui, {
        top = function(width, layer) return toolbar(reader, layer, width) end,
        bottom = function(width, layer) return placeBar(reader, layer, width) end,
    })
end

---------------------------------------------------------------------------
-- Aa
---------------------------------------------------------------------------

local PICTURES = theme.u(44) -- height of a row of pictured choices

--- A small A, the steps between, a large A.
local function sizeRow(reader, layer, width)
    local levels, at = Defaults.LEVELS.size, Defaults.level("size")
    local ticks = {}
    for i = 1, #levels do ticks[i] = (i - 1) / (#levels - 1) end
    local function set(i)
        i = math.max(1, math.min(#levels, i))
        if i == at then return end
        Defaults.set("size", levels[i])
        layer:update()
    end
    local small = kit.target(kit.text("A", "strong"), function() set(at - 1) end, nil, "left")
    local large = kit.target(kit.text("A", "title"), function() set(at + 1) end, nil, "right")
    return kit.row{
        small,
        Scrubber:new{
            width = width - small:getSize().w - large:getSize().w, fraction = (at - 1) / (#levels - 1), ticks = ticks,
            on_set = function(fraction) set(math.floor(fraction * (#levels - 1) + 0.5) + 1) end,
        },
        large,
    }
end

--- The fonts side by side, each named in its own letters; four at a time.
local function fontRow(reader, layer, width)
    local fonts, current, per_page = Defaults.fonts(), Defaults.get("font"), 4
    local pages = math.ceil(#fonts / per_page)
    if not layer.font_page then
        layer.font_page = 1
        for i, font in ipairs(fonts) do
            if font.name == current then layer.font_page = math.ceil(i / per_page) end
        end
    end
    local side = pages > 1 and theme.touch or 0
    local room = width - 2 * side
    local items = {}
    for i = (layer.font_page - 1) * per_page + 1, math.min(#fonts, layer.font_page * per_page) do
        local font = fonts[i]
        table.insert(items, { font.name, mark = TextWidget:new{
            text = font.name, face = Font:getFace(font.file, theme.style.body[2], font.index),
            fgcolor = theme.black, max_width = math.floor(room / per_page) - theme.gap.m,
        } })
    end
    local segment = kit.segment(items, current, function(name) Defaults.set("font", name); layer:update() end, room, PICTURES)
    if pages == 1 then return segment end
    local function turn(icon, step, align)
        return kit.target(kit.icon(icon), function()
            layer.font_page = (layer.font_page + step - 1) % pages + 1
            layer:update()
        end, side, align)
    end
    return kit.row{ turn("back", -1, "left"), segment, turn("forward", 1, "right") }
end

--- A word over a row of pictures to choose from.
local function pictured(reader, layer, width, label, key, value, items)
    return kit.col{
        kit.text(label, "small"), kit.v("s"),
        kit.segment(items, value, function(to) Defaults.set(key, to); layer:update() end, width, PICTURES),
    }
end

--- One sheet for how text looks. The page above it changes at once.
function panels.type(reader)
    if reader.ui.paging then
        Layer.show(reader.ui, { bottom = function(width, layer)
            return kit.spread(width, kit.text("White edges", "body"), kit.segment({ { 1, "Trimmed" }, { 3, "Shown" } },
                reader.ui.document.configurable.trim_page == 3 and 3 or 1, function(value)
                    reader:setTrim(value == 1)
                    layer:update()
                end, math.floor(width * 0.6)))
        end })
        return
    end
    Layer.show(reader.ui, { bottom = function(width, layer)
        local half = math.floor((width - theme.gap.l) / 2)
        local function levels(key, picture)
            local items = {}
            for i, value in ipairs(Defaults.LEVELS[key]) do items[i] = { value, icon = picture .. "-" .. i } end
            return items, Defaults.LEVELS[key][Defaults.level(key)]
        end
        local spacing, spaced = levels("line_spacing", "spacing")
        local margins, margin = levels("margins", "margins")
        return kit.col{
            sizeRow(reader, layer, width), kit.v("m"),
            fontRow(reader, layer, width), kit.v("l"),
            kit.row{
                pictured(reader, layer, half, "Line spacing", "line_spacing", spaced, spacing), kit.h("l"),
                pictured(reader, layer, half, "Margins", "margins", margin, margins),
            },
            kit.v("l"),
            kit.row{
                pictured(reader, layer, half, "Alignment", "align", Defaults.get("align"),
                    { { "justify", icon = "align-justify" }, { "left", icon = "align-left" } }), kit.h("l"),
                pictured(reader, layer, half, "Bold", "bold", Defaults.get("bold"),
                    { { false, mark = kit.text("Aa", "body") }, { true, mark = kit.text("Aa", "strong") } }),
            },
        }
    end })
end

---------------------------------------------------------------------------
-- Full-page lists over the book
---------------------------------------------------------------------------

local Page = kit.Screen:extend{}
function Page:onBack() UIManager:close(self, "flashui"); return true end
Page.onHomePressed = Page.onBack
function Page:onResume() end -- the open book minds sleeping and waking
function Page:onRequestSuspend() end

--- Opens a list at the page that holds item `at`. empty: a line and a note for kit.empty.
local function listPage(title, items, row, at, empty)
    local page = Page:extend{ title = title }
    function page:build(width, height)
        if #items == 0 then return kit.empty(width, height, empty[1], { note = empty[2] }) end
        if not self.page and at then
            local sample = row(self, items[1], width)
            self.page = math.ceil(at / math.max(1, math.floor((height - theme.touch - theme.gap.m) / sample:getSize().h)))
            sample:free()
        end
        return kit.list(self, width, height, items, function(item) return row(self, item, width) end)
    end
    UIManager:show(page:new{})
end

function panels.contents(reader)
    local toc = reader.ui.toc.toc
    local current = reader.ui.toc:getTocIndexByPage(reader:currentPage())
    local pages = reader:pageCount()
    listPage("Contents", toc, function(page, chapter, width)
        local here = toc[current] == chapter
        local right = kit.text(Format.percent(chapter.page / pages), "small", { color = here and theme.blue or theme.secondary })
        local indent = theme.gap.l * math.min(chapter.depth - 1, 3)
        local title = kit.text(reader.ui.toc:cleanUpTocTitle(chapter.title, true), here and "strong" or "body",
            { width = width - indent - right:getSize().w - theme.gap.l, color = here and theme.blue or nil })
        return kit.item(width, kit.row{ kit.h(indent), title }, right, function()
            page:onBack()
            if chapter.xpointer then reader:go("GotoXPointer", chapter.xpointer) else reader:go("GotoPage", chapter.page) end
        end)
    end, current, { "No chapters listed.", "This book comes without contents. The line at the foot of the page still takes you anywhere." })
end

--- A row of fixed height: two lines from the book above a gray one.
local function quoteRow(width, text, note, meta, on_tap, on_hold)
    local gray = kit.text(note, "small", { width = width - meta:getSize().w - theme.gap.l, color = theme.secondary })
    local quote = kit.para(text, "prose", width, { lines = 2 })
    local missing = 2 * quote:getLineHeight() - quote:getSize().h
    return kit.tap(kit.col{
        kit.v("m"), quote, kit.v("s"),
        kit.spread(width, gray, meta), kit.v(math.max(0, missing) + theme.gap.m), kit.rule(width),
    }, on_tap, on_hold)
end

function panels.notes(reader)
    local list = reader.ui.annotation.annotations
    local pages = reader:pageCount()
    listPage("Notes", list, function(page, item, width)
        local meta = kit.text(Format.percent((item.pageno or 1) / pages), "small", { color = theme.secondary })
        local text = item.drawer and util.trim(item.text or "") or "Bookmark"
        local note = item.note and "Note: " .. item.note:gsub("%s+", " ") or item.chapter or ""
        return quoteRow(width, text, note, meta, function()
            page:onBack()
            reader:go(reader.ui.rolling and "GotoXPointer" or "GotoPage", item.page)
        end, function(_, dimen)
            panels.marked(reader, reader.ui.annotation:getItemIndex(item), { dimen }, function() page:update() end)
        end)
    end, nil, { "No notes yet.", "Hold a word on the page, then drag to the end of the passage." })
end

---------------------------------------------------------------------------
-- Highlights and notes
---------------------------------------------------------------------------

local function setNote(reader, item, text)
    local had = item.note
    item.note = text
    -- nb_* keep the statistics plugin's counts right; no index_modified: this is an edit.
    local change = { item }
    if text and not had then change.nb_highlights_added, change.nb_notes_added = -1, 1 end
    if had and not text then change.nb_highlights_added, change.nb_notes_added = 1, -1 end
    reader.ui:handleEvent(Event:new("AnnotationsModified", change))
    reader.ui.highlight:writePdfAnnotation("content", item, text or "")
    UIManager:setDirty(reader.ui.dialog, "ui")
end

local function askNote(reader, item, done)
    kit.prompt({ hint = "Note", text = item.note, action = "Save", lines = 4, optional = true }, function(text)
        if text == "" and not item.note then return end
        setNote(reader, item, text ~= "" and text or nil)
        if done then done() end
    end)
end

--- Where a passage is on the screen.
local function screenBoxes(reader, passage)
    local ui = reader.ui
    if ui.rolling then return ui.document:getScreenBoxesFromPositions(passage.pos0, passage.pos1, true) or {} end
    local boxes = {}
    for _, box in ipairs(passage.pboxes or passage.sboxes or {}) do
        local shown = ui.view:pageToScreenTransform(passage.pos0.page, box)
        if shown then table.insert(boxes, shown) end
    end
    return boxes
end

--- What to do with the words just selected.
function panels.selection(reader)
    local highlight = reader.ui.highlight
    local selected = highlight.selected_text
    if not selected or not selected.pos0 then return highlight:clear() end
    local function save()
        local index = highlight:saveHighlight()
        return reader.ui.annotation.annotations[index]
    end
    local actions = {
        { "highlight", "Highlight", save },
        { "note", "Note", function()
            local item = save()
            if item then askNote(reader, item) end
        end },
        { "copy", "Copy", function() Device.input.setClipboardText(util.cleanupSelectedText(selected.text)) end },
    }
    if #(reader.ui.dictionary.enabled_dict_names or {}) > 0 then
        table.insert(actions, { "lookup", "Look up", function() panels.lookup(reader, selected.text) end })
    end
    -- The selection goes with the bar; `selected` outlives it for the action.
    for _, action in ipairs(actions) do
        local run = action[3]
        action[3] = function()
            highlight.selected_text = selected
            run()
            highlight.selected_text = nil
            UIManager:setDirty(reader.ui.dialog, "ui")
        end
    end
    Layer.show(reader.ui, {
        beside = { boxes = screenBoxes(reader, selected), actions = actions },
        on_close = function() highlight:clear() end,
    })
end

--- What to do with a highlight. boxes: where it is, when not on the page itself.
function panels.marked(reader, index, boxes, changed)
    local item = reader.ui.annotation.annotations[index]
    if not item then return end
    local actions = { { "remove", "Remove", function()
        reader.ui.bookmark:removeItem(item, index)
        if changed then changed() end
    end } }
    if item.drawer then
        table.insert(actions, 1, { "note", "Note", function() askNote(reader, item, changed) end })
    end
    Layer.show(reader.ui, { beside = { boxes = boxes or screenBoxes(reader, item), actions = actions } })
end

--- What the installed dictionaries say about a word.
function panels.lookup(reader, word)
    local dictionary = reader.ui.dictionary
    if #(dictionary.enabled_dict_names or {}) == 0 then return end
    word = dictionary:cleanSelection(word)
    require("ui/trapper"):wrap(function()
        dictionary.lookup_progress_msg = false
        local results = dictionary:startSdcv(word, dictionary.enabled_dict_names, true)
        local n = 1
        kit.sheet(function(width, sheet)
            local result = results[n]
            if result.no_result then return kit.para("No entry for \u{201C}" .. word .. "\u{201D}.", "body", width) end
            local source = kit.text(result.dict, "small", { color = theme.secondary, width = math.floor(width / 2) })
            local col = kit.col{
                kit.spread(width, kit.text(result.word, "book_l", { width = width - source:getSize().w - theme.gap.l }), source),
                kit.v("m"),
                kit.para(util.trim(util.htmlToPlainTextIfHtml(result.definition)), "prose", width, { lines = 12 }),
            }
            if #results > 1 then
                table.insert(col, kit.pager(width, n, #results, function(step) n = n + step; sheet:update() end))
            end
            return col
        end)
    end)
end

---------------------------------------------------------------------------
-- Search in the book
---------------------------------------------------------------------------

local CONTEXT_WORDS, MOST_HITS = 8, 1000

function panels.search(reader)
    kit.prompt({ hint = "Search in this book", text = reader.searched, action = "Search" }, function(text)
        reader.searched = text
        local _, close = kit.busy("Searching")
        local Trapper = require("ui/trapper")
        Trapper:wrap(function()
            local completed, hits = Trapper:dismissableRunInSubprocess(function()
                return reader.ui.document:findAllText(text, true, CONTEXT_WORDS, MOST_HITS, false, 0x00FF)
            end, false)
            close()
            if completed then panels.results(reader, text, hits or {}) end
        end)
    end)
end

local function hitText(hit)
    local B, E = TextBoxWidget.PTF_BOLD_START, TextBoxWidget.PTF_BOLD_END
    local function clean(part) return ((part or ""):gsub("%s+", " ")) end
    local after = util.trim(clean(hit.next_text))
    if not after:find("^[,.;:!?)'\"\u{2019}]") then after = " " .. after end
    return TextBoxWidget.PTF_HEADER .. util.trim(clean(hit.prev_text) .. " ") .. " "
        .. B .. clean(hit.matched_word_prefix) .. clean(hit.matched_text) .. clean(hit.matched_word_suffix) .. E
        .. after
end

function panels.results(reader, text, hits, at)
    local ui, pages = reader.ui, reader:pageCount()
    for i, hit in ipairs(hits) do
        hit.n, hit.page = i, hit.page or (ui.rolling and ui.document:getPageFromXPointer(hit.start) or hit.start)
    end
    local title = #hits == 1 and "1 result for " or #hits .. " results for "
    listPage(title .. "\u{201C}" .. text .. "\u{201D}", hits, function(page, hit, width)
        local meta = kit.text(Format.percent(hit.page / pages), "small", { color = theme.secondary })
        return quoteRow(width, hitText(hit), reader:chapter(hit.page) or "", meta, function()
            page:onBack()
            ui.link:addCurrentLocationToStack()
            panels.hit(reader, text, hits, hit.n)
        end)
    end, at, { "Not in this book.", "Try fewer letters or another spelling." })
end

--- One result on its page, with the way to the others.
function panels.hit(reader, text, hits, n)
    local ui, layer = reader.ui, nil
    local function mark()
        local hit = hits[n]
        if ui.rolling then
            ui.document:clearSelection()
            ui.rolling:onGotoXPointer(hit.start)
            ui.document:getTextFromXPointers(hit.start, hit["end"], true)
        else
            ui.view.highlight.temp = {}
            ui:handleEvent(Event:new("GotoPage", hit.page))
            local boxes = {}
            for i, box in ipairs(hit.boxes or {}) do boxes[i] = ui.document:nativeToPageRectTransform(hit.page, box) end
            ui.view.highlight.temp[hit.page] = boxes
        end
        UIManager:setDirty(ui.dialog, "ui")
    end
    mark()
    local function step(by)
        return function()
            n = (n + by - 1) % #hits + 1
            mark()
            layer:update()
        end
    end
    layer = Layer.show(ui, {
        bottom = function(width)
            return kit.spread(width, kit.text(n .. " of " .. #hits, "body", { color = theme.secondary }), kit.row{
                kit.target(kit.icon("back"), step(-1)), kit.h("m"), kit.target(kit.icon("forward"), step(1)), kit.h("m"),
                kit.target(kit.text("All results", "body"), function() layer:onClose(); panels.results(reader, text, hits, n) end),
            }, theme.touch)
        end,
        on_close = function()
            ui.highlight:clear()
            UIManager:setDirty(ui.dialog, "ui")
        end,
    })
end

---------------------------------------------------------------------------
-- The rest
---------------------------------------------------------------------------

--- The last page was turned.
function panels.ending(reader)
    local App, book = app(), reader.book
    local following = book and book.seriesName and Format.nextInSeries(book, App.books:list({ series = book.seriesName }))
    local function finish(following_book)
        reader.ui.status:markBook(true)
        reader:leave()
        UIManager:nextTick(function()
            if book then
                App.books:setFinished(book.id, true)
                App:refresh()
            end
            if following_book then App:open(following_book) end
        end)
    end
    kit.sheet(function(width, sheet)
        local function action(fn) return function() sheet:onClose(); fn() end end
        local col = kit.col{
            kit.text("The end", "title"),
            kit.para(book and book.title or reader.ui.doc_props.display_title, "body", width, { color = theme.secondary, lines = 2 }),
            kit.v("m"),
        }
        if following then
            local label = kit.text("Next in the series", "body")
            table.insert(col, kit.item(width, label, kit.text(following.title, "strong",
                { width = width - label:getSize().w - theme.gap.l }), action(function() finish(following) end)))
            table.insert(col, kit.v("m"))
        end
        table.insert(col, kit.spread(width, kit.target(kit.text("Home", "body"), action(function() reader:leave() end), nil, "left"),
            kit.button("Mark finished", action(finish))))
        return col
    end)
end

--- A picture from the book, as large as the screen allows. A tap puts it away.
function panels.picture(image)
    local screen = Device.screen
    local w, h = screen:getWidth(), screen:getHeight()
    local viewer
    local function close() UIManager:close(viewer, "flashui") end
    viewer = kit.tap(FrameContainer:new{
        background = theme.white, bordersize = 0, padding = 0,
        CenterContainer:new{
            dimen = Geom:new{ w = w, h = h },
            require("ui/widget/imagewidget"):new{ image = image, width = w, height = h, scale_factor = 0 },
        },
    }, close)
    viewer.covers_fullscreen = true
    if Device:hasKeys() then
        viewer.key_events = { Back = { { Device.input.group.Back } } }
        viewer.onBack = function() close(); return true end
    end
    UIManager:show(viewer, "flashui")
end

return panels
