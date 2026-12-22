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
local LeftContainer = require("ui/widget/container/leftcontainer")
local TextWidget = require("ui/widget/textwidget")
local TextBoxWidget = require("ui/widget/textboxwidget")
local UIManager = require("ui/uimanager")
local hooks = require("apps/margin/hooks")
local kit = require("apps/margin/kit")
local theme = require("apps/margin/theme")
local util = require("util")

local panels = {}

local function app() return require("apps/margin/app") end

--- Words spread from margin to margin; the space between belongs to their touch areas.
-- words = { { label, fn }, ... }
local function wordRow(width, words)
    local row, texts, gap = kit.row{}, {}, width
    for i, word in ipairs(words) do
        texts[i] = kit.text(word[1], "body")
        gap = gap - texts[i]:getSize().w
    end
    gap = math.floor(gap / math.max(1, #words - 1))
    for i, word in ipairs(words) do
        local edge = i == 1 and "left" or i == #words and "right" or nil
        table.insert(row, kit.target(texts[i], word[2], texts[i]:getSize().w + math.floor(gap / (edge and 2 or 1)), edge))
    end
    return row
end

---------------------------------------------------------------------------
-- The overlay: top bar, scrubber, Aa and Light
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
    local ticks, pages, out = reader.ui.toc:getTocTicks()[1] or {}, reader:pageCount(), {}
    if #ticks > 60 then return out end -- a comb, not a guide
    for i, page in ipairs(ticks) do out[i] = (page - 1) / pages end
    return out
end

local function topBar(reader, layer, width)
    local height = theme.u(56)
    local size = theme.u(22)
    local right = kit.row{
        kit.target(kit.icon("search", size), function() layer:onClose(); panels.search(reader) end),
        kit.target(kit.icon(reader.ui.bookmark:isPageBookmarked() and "bookmark-on" or "bookmark", size), function()
            reader.ui.bookmark:onToggleBookmark()
            layer:update()
        end, nil, "right"),
    }
    local back = kit.tap(LeftContainer:new{ dimen = Geom:new{ w = theme.touch, h = height }, kit.icon("back") },
        function() layer:onClose(); reader:leave() end)
    local title = kit.text(reader.book and reader.book.title or reader.ui.doc_props.display_title, "book_m",
        { width = width - back:getSize().w - right:getSize().w - theme.gap.m })
    -- The hidden way to KOReader's own menus (hooks.lua): hold the title.
    title = kit.tap(LeftContainer:new{ dimen = Geom:new{ w = title:getSize().w, h = height }, title }, function() end, function()
        if not hooks.escapeEnabled() then return end
        layer:onClose()
        kit.prompt({ hint = "PIN", action = "OK", secret = true }, function(pin) hooks.escape(pin, reader.ui) end)
    end)
    return kit.spread(width, kit.row{ back, title }, right, height)
end

local function mainSheet(reader, layer, width)
    local percent = kit.text(Format.percent(reader:percent()), "strong")
    local chapter = reader:chapter() or reader.ui.doc_props.display_title
    local from = reader:cameFrom()
    local under = from and kit.target(kit.text("Back to " .. from, "small", { color = theme.blue }),
        function() reader:goBack(); layer:update() end, theme.u(140), "left")
        or kit.text(reader:timeLeft(), "small", { color = theme.secondary })
    local words = {}
    if #reader.ui.toc.toc > 0 then
        table.insert(words, { "Contents", function() layer:onClose(); panels.contents(reader) end })
    end
    table.insert(words, { "Highlights", function() layer:onClose(); panels.highlights(reader) end })
    table.insert(words, { reader.ui.rolling and "Aa" or "Page", function() layer.panel = "type"; layer:update() end })
    if Device:hasFrontlight() then
        table.insert(words, { "Light", function() layer.panel = "light"; layer:update() end })
    end
    return kit.col{
        kit.spread(width, kit.text(chapter, "strong", { width = width - percent:getSize().w - theme.gap.l }), percent),
        kit.spread(width, under,
            kit.text("Page " .. reader:currentPage() .. " of " .. reader:pageCount(), "small", { color = theme.secondary }),
            theme.touch),
        Scrubber:new{
            width = width, fraction = reader:percent(), ticks = chapterTicks(reader),
            on_set = function(fraction)
                reader:go("GotoPage", math.max(1, math.min(reader:pageCount(), math.floor(fraction * reader:pageCount() + 0.5))))
                layer:update()
            end,
        },
        kit.v("m"),
        wordRow(width, words),
    }
end

--- A label left, its control in the right part.
local function setting(width, label, control)
    return kit.spread(width, kit.text(label, "body"), control, theme.u(52))
end

local function stepper(reader, layer, width, key)
    local levels = Defaults.LEVELS[key]
    return kit.slider(math.floor(width * 0.62), Defaults.level(key) - 1, #levels - 1, function(at)
        reader:set(key, levels[at + 1])
        layer:update()
    end)
end

local function typeSheet(reader, layer, width)
    local wide = math.floor(width * 0.62)
    if reader.ui.paging then
        return setting(width, "White edges", kit.segment({ { 1, "Trimmed" }, { 3, "Shown" } },
            reader.ui.document.configurable.trim_page == 3 and 3 or 1, function(value)
                reader:setTrim(value == 1)
                layer:update()
            end, wide))
    end
    local function set(key, value) reader:set(key, value); layer:update() end
    local font = kit.target(kit.row{ kit.text(Defaults.get("font"), "body"), kit.h("s"), kit.icon("forward", theme.u(14)) },
        function() layer.panel = "fonts"; layer:update() end, wide, "right")
    return kit.col{
        setting(width, "Font", font),
        setting(width, "Size", stepper(reader, layer, width, "size")),
        setting(width, "Line spacing", stepper(reader, layer, width, "line_spacing")),
        setting(width, "Margins", stepper(reader, layer, width, "margins")),
        setting(width, "Alignment", kit.segment({ { "justify", "Justified" }, { "left", "Left" } }, Defaults.get("align"),
            function(value) set("align", value) end, wide)),
        setting(width, "Weight", kit.segment({ { false, "Regular" }, { true, "Bold" } }, Defaults.get("bold"),
            function(value) set("bold", value) end, wide)),
    }
end

--- Each font named in its own letters.
local function fontSheet(reader, layer, width)
    local fonts, per_page, current = Defaults.fonts(), 6, Defaults.get("font")
    local pages = math.ceil(#fonts / per_page)
    layer.font_page = math.min(layer.font_page or 1, pages)
    local col = kit.col{
        kit.tap(kit.row{
            LeftContainer:new{ dimen = Geom:new{ w = theme.touch, h = theme.touch }, kit.icon("back") }, kit.text("Font", "strong"),
        }, function() layer.panel = "type"; layer:update() end),
    }
    for i = (layer.font_page - 1) * per_page + 1, math.min(#fonts, layer.font_page * per_page) do
        local font = fonts[i]
        table.insert(col, kit.item(width, TextWidget:new{
            text = font.name, face = Font:getFace(font.file, theme.style.body[2] + 1, font.index), fgcolor = theme.black,
            max_width = width - theme.touch,
        }, font.name == current and kit.icon("check") or nil, function() reader:set("font", font.name); layer:update() end))
    end
    if pages > 1 then
        table.insert(col, kit.pager(width, layer.font_page, pages, function(step)
            layer.font_page = layer.font_page + step
            layer:update()
        end))
    end
    return col
end

local LIGHT_STEPS = 20

local function lightSheet(layer, width)
    local powerd = Device:getPowerDevice()
    local function row(label, value, min, max, set)
        return setting(width, label, kit.slider(math.floor(width * 0.72),
            math.floor((value - min) / (max - min) * LIGHT_STEPS + 0.5), LIGHT_STEPS, function(at)
                set(min + math.floor((max - min) * at / LIGHT_STEPS + 0.5))
                layer:update()
            end))
    end
    local col = kit.col{
        row("Brightness", powerd:frontlightIntensity(), powerd.fl_min, powerd.fl_max, function(v) powerd:setIntensity(v) end),
    }
    if Device:hasNaturalLight() then
        table.insert(col, row("Warmth", powerd:frontlightWarmth(), 0, 100, function(v) powerd:setWarmth(v) end))
    end
    return col
end

function panels.overlay(reader)
    Layer.show(reader.ui, {
        panel = "main",
        top = function(width, layer) return topBar(reader, layer, width) end,
        bottom = function(width, layer)
            if layer.panel == "type" then return typeSheet(reader, layer, width) end
            if layer.panel == "fonts" then return fontSheet(reader, layer, width) end
            if layer.panel == "light" then return lightSheet(layer, width) end
            return mainSheet(reader, layer, width)
        end,
    })
end

---------------------------------------------------------------------------
-- Full-page lists over the book
---------------------------------------------------------------------------

local Page = kit.Screen:extend{}
function Page:onBack() UIManager:close(self, "flashui"); return true end
function Page:onResume() end -- the open book minds sleeping and waking
function Page:onRequestSuspend() end

--- Opens a list at the page that holds item `at`.
local function listPage(title, items, row, at, empty)
    local page = Page:extend{ title = title }
    function page:build(width, height)
        if #items == 0 then return kit.col{ kit.v("l"), kit.para(empty, "body", width, { color = theme.secondary }) } end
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
    end, current)
end

--- A row of fixed height: two lines from the book above a gray one.
local function quoteRow(width, text, note, meta, on_tap)
    local gray = kit.text(note, "small", { width = width - meta:getSize().w - theme.gap.l, color = theme.secondary })
    local quote = kit.para(text, "prose", width, { lines = 2 })
    local missing = 2 * quote:getLineHeight() - quote:getSize().h
    return kit.tap(kit.col{
        kit.v("m"), quote, kit.v(math.max(0, missing) + theme.gap.s),
        kit.spread(width, gray, meta), kit.v("m"), kit.rule(width),
    }, on_tap)
end

function panels.highlights(reader)
    local list = reader.ui.annotation.annotations
    local pages = reader:pageCount()
    listPage("Highlights", list, function(page, item, width)
        local meta = kit.text(Format.percent((item.pageno or 1) / pages), "small", { color = theme.secondary })
        local text = item.drawer and util.trim(item.text or "") or "Bookmark"
        local note = item.note and "Note: " .. item.note:gsub("%s+", " ") or item.chapter or ""
        return quoteRow(width, text, note, meta, function()
            panels.highlight(reader, reader.ui.annotation:getItemIndex(item), {
                go = function()
                    page:onBack()
                    reader:go(reader.ui.rolling and "GotoXPointer" or "GotoPage", item.page)
                end,
                changed = function() page:update() end,
            })
        end)
    end, nil, "No highlights yet. Hold a word on the page, then drag to the end of the passage.")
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
    kit.prompt({ hint = "Note", text = item.note, action = "Save", lines = 4 }, function(text)
        setNote(reader, item, text)
        if done then done() end
    end)
end

--- What to do with the words just selected. Goes to the top edge when they are at the bottom.
function panels.selection(reader)
    local highlight = reader.ui.highlight
    local selected = highlight.selected_text
    if not selected then return end
    local layer
    local function close() layer.on_close = nil; layer:onClose() end
    local function save()
        local index = highlight:saveHighlight()
        close()
        highlight:clear()
        return reader.ui.annotation.annotations[index]
    end
    local words = {
        { "Highlight", save },
        { "Note", function()
            local item = save()
            if item then askNote(reader, item) end
        end },
        { "Copy", function()
            Device.input.setClipboardText(util.cleanupSelectedText(selected.text))
            close()
            highlight:clear()
        end },
    }
    if #(reader.ui.dictionary.enabled_dict_names or {}) > 0 then
        table.insert(words, { "Look up", function() close(); highlight:lookupDict() end })
    end
    local boxes = selected.sboxes
    local low = boxes and #boxes > 0 and boxes[#boxes].y + boxes[#boxes].h > reader.ui.dimen.h - theme.u(120)
    local function row(width) return wordRow(width, words) end
    layer = Layer.show(reader.ui, {
        top = low and row or nil, bottom = not low and row or nil,
        on_close = function() highlight:clear() end,
    })
end

--- What the installed dictionaries say about a word.
function panels.lookup(reader, word)
    local dictionary = reader.ui.dictionary
    local function clear() reader.ui.highlight:clear() end
    if #(dictionary.enabled_dict_names or {}) == 0 then return clear() end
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
        end, clear)
    end)
end

--- A highlight that exists. opts (from the list): go(), changed().
function panels.highlight(reader, index, opts)
    opts = opts or {}
    local item = reader.ui.annotation.annotations[index]
    if not item then return end
    kit.sheet(function(width, sheet)
        local function action(fn) return function() sheet:onClose(); fn() end end
        local words = { { "Remove", action(function()
            reader.ui.bookmark:removeItem(item, index)
            if opts.changed then opts.changed() end
        end) } }
        if item.note then
            table.insert(words, { "Remove note", action(function()
                setNote(reader, item, nil)
                if opts.changed then opts.changed() end
            end) })
        end
        if item.drawer then
            table.insert(words, { item.note and "Edit note" or "Add note", action(function() askNote(reader, item, opts.changed) end) })
        end
        if opts.go then table.insert(words, { "Go to page", action(opts.go) }) end
        local col = kit.col{}
        if opts.go and item.drawer then
            table.insert(col, kit.para(util.trim(item.text or ""), "prose", width, { lines = 8 }))
            table.insert(col, kit.v("m"))
        end
        if item.note then
            table.insert(col, kit.para(item.note, "body", width, { lines = 8 }))
            table.insert(col, kit.v("m"))
        end
        table.insert(col, wordRow(width, words))
        return col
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
    end, at, "Nothing found. Try fewer letters or another spelling.")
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
