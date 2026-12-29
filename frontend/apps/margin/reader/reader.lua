--[[--
Potato's reader: the page, a quiet footer, and our own bars and sheets where
KOReader has menus. ReaderUI and its engines do the reading; attach() swaps the
visible parts on that one instance, so stock mode (hooks.lua) is untouched.
]]

local Defaults = require("apps/margin/reader/defaults")
local Device = require("device")
local Event = require("ui/event")
local EventListener = require("ui/widget/eventlistener")
local Format = require("apps/margin/reader/format")
local ImageWidget = require("ui/widget/imagewidget")
local Size = require("ui/size")
local Sync = require("apps/margin/reader/sync")
local UIManager = require("ui/uimanager")
local kit = require("apps/margin/kit")
local logger = require("logger")
local theme = require("apps/margin/theme")
local util = require("util")
local Screen = Device.screen

local Reader = EventListener:extend{}

local FOOTER_MODES = { "chapter", "time", "page", "none" }

local function app() return require("apps/margin/app") end
local function panels() return require("apps/margin/reader/panels") end
local function done() return true end
-- For events other modules have to see too: true would stop them.
local function pass() end

--- Once, before the first book: type settings, and the database reading sessions go to.
-- The statistics plugin would ask about a missing database in a dialog of its own.
function Reader.prepare()
    Defaults.setup()
    for _, plugin in ipairs(require("pluginloader"):loadPlugins()) do
        if plugin.name == "statistics" then
            local SQ3 = require("lua-ljsqlite3/init")
            local path = require("datastorage"):getSettingsDir() .. "/statistics.sqlite3"
            local function ensure()
                local conn = SQ3.open(path)
                local ok, err = pcall(function()
                    if not conn:exec("PRAGMA table_info('book');") then plugin:createDB(conn) end
                end)
                conn:close()
                return ok, err
            end
            local ok, err = ensure()
            if not ok then
                logger.warn("Potato: damaged statistics database set aside:", err)
                os.rename(path, path .. ".damaged")
                ensure()
            end
            G_reader_settings:readSetting(plugin.settings_key, plugin.default_settings).convert_to_db = true
        end
    end
end

function Reader.attach(ui)
    local self = Reader:new{ ui = ui }
    ui:registerModule("potato", self)
    if app().service then
        self.service = app().service
        for _, file in ipairs(self.service.delivery:entries()) do
            if file.path == ui.document.file then self.file = file end
        end
        self.book = app().reading and app().reading.id and app().reading or app().books:byPath(ui.document.file)
    end

    local function overlay() panels().overlay(self); return true end
    ui.menu.onReaderReady, ui.menu.onSetDimensions = pass, pass
    for _, name in ipairs({ "onShowMenu", "onPressMenu", "onKeyPressShowMenu" }) do ui.menu[name] = overlay end
    ui.config.initGesListener, ui.config.onSetDimensions, ui.config.onShowConfigMenu = pass, pass, overlay

    -- The stock footer still works out the percentage, unseen and without taking room.
    local footer = ui.view.footer
    footer.getHeight = function() return 0 end
    footer.applyFooterMode = function(this) this.mode, this.view.footer_visible = this.mode_list.off, false end
    footer:applyFooterMode()
    local progress = footer.getBookProgress
    footer.getBookProgress = function(this) return self:settledProgress() or progress(this) end
    footer.TapFooter, footer.onHoldFooter = done, done

    -- A bookmarked page wears the toolbar's own mark; the stock one is a faint outline.
    local dogear = ui.view.dogear
    dogear.setupDogear = pass
    dogear.icon = kit.icon("bookmark-on", theme.u(24))
    dogear.vgroup[2] = kit.row{ dogear.icon, kit.h("s") }
    dogear.vgroup:resetLayout()

    ui.view.flipping.paintTo = pass -- corner icons while the engine re-renders

    ui.back.onBack = function()
        if self:cameFrom() then self:goBack() else self:leave() end
        return true
    end
    ui.link.onGoToExternalLink = function(_, url)
        kit.ask("This link leads out of the book, to " .. (url:match("^%w+://([^/]+)") or url) .. ".", { { "OK" } })
        return true
    end
    ui.link.openFileFromLink = done
    local footnote = ui.link.showAsFootnotePopup
    ui.link.showAsFootnotePopup = function(...)
        -- Its padding is a shared constant; ours is roomier.
        local padding = Size.padding.large
        Size.padding.large = theme.gap.l
        local shown = footnote(...)
        Size.padding.large = padding
        return shown
    end
    ui.dictionary.onLookupWord = function(_, word) panels().lookup(self, word); return true end
    ui.wikipedia.onLookupWikipedia = done
    ui.status.onEndOfBook = function() panels().ending(self); return true end
    if ui.rolling then
        ui.rolling.showSuggestReloadConfirmBox = done
        ui.rolling.checkXPointersAndProposeDOMVersionUpgrade = done
        ui.rolling.showEngineProgress = done
    end

    local highlight = ui.highlight
    highlight.onShowHighlightMenu = function() panels().selection(self); return true end
    highlight.showChooseHighlightDialog = function(_, tapped) panels().marked(self, tapped[1]); return true end
    local onHold = highlight.onHold
    highlight.onHold = function(this, arg, ges)
        local pos = ui.view:screenToPageTransform(ges.pos)
        local image = pos and ui.document:getImageFromPosition(pos)
        if image then
            panels().picture(image)
            return true
        end
        return onHold(this, arg, ges)
    end

    ui.view:registerViewModule("potato", { paintTo = function(_, bb, x, y)
        if not self:paintCover(bb, x, y) then self:paintFooter(bb, x, y) end
    end })
end

--- Every book follows the same type settings: copies KOReader kept with this one go.
function Reader:onDocSettingsLoad(settings)
    if not self.ui.rolling then return end
    for key in pairs(settings.data) do
        -- Old books need their own rendering mode, or their highlights move.
        if key:sub(1, 5) == "copt_" and key ~= "copt_block_rendering_mode" then settings.data[key] = nil end
    end
    for _, key in ipairs({ "font_face", "font_family_fonts", "style_tweaks", "css" }) do settings:delSetting(key) end
end

---------------------------------------------------------------------------
-- Life of an open book
---------------------------------------------------------------------------

function Reader:onReaderReady()
    -- crengine shows a page of its own for a file it can't read.
    local props = self.ui.rolling and self.ui.document:getProps()
    if props and (props.title or ""):find("^ERROR: ") then
        self.book = nil
        UIManager:nextTick(function() self:leave() end)
        return
    end
    self:setupZones()
    self.page = self:currentPage()
    self.ready = true
    Reader.opened = true
    if not self.ui.doc_settings:has("margin_since") then self.ui.doc_settings:saveSetting("margin_since", os.time()) end
    Sync.verify(self.ui)
    -- A type change reloads the book behind the scenes: that isn't opening it.
    if Reader.asked == self.ui.document.file then return end
    Reader.asked = self.ui.document.file
    -- The page first, then the question.
    UIManager:scheduleIn(0.5, function() self:check() end)
end

--- Asks whether the reader got further on another device.
function Reader:check()
    if not self.file or not self.file.hash or not self.ui.document then return end
    Sync.onOpen(self.service, self.ui, self.file.hash, function(decision) self:offer(decision) end)
end

function Reader:offer(decision)
    if decision.first and not decision.reset then return self:jump(decision.remote) end
    require("apps/margin/screens/quick").close() -- one sheet at a time
    kit.ask(Format.elsewhere(decision, self:percent()), {
        { "Stay here", function() self:touched() end },
        { "Go there", function() self:jump(decision.remote) end },
    })
end

--- From quick settings: takes what is newer, or sends what we have.
function Reader:syncNow()
    if not self.file or not self.file.hash or app().syncing then return end
    local function status(syncing, failed)
        app().syncing, app().sync_error = syncing, failed
        app():refresh()
    end
    status(true)
    Sync.onOpen(self.service, self.ui, self.file.hash, function(decision)
        status(false)
        self:offer(decision)
    end, function(reached)
        if reached then
            Sync.push(self.service, self.ui, self.file.hash, true)
            self.service.store:ns("sync").last_sync_at = os.time()
        end
        status(false, not reached or nil)
    end)
end

function Reader:jump(remote)
    local ui, where = self.ui, remote.progress
    if ui.rolling and type(where) == "string" and ui.document:isXPointerInDocument(where) then
        ui:handleEvent(Event:new("GotoXPointer", where))
    elseif ui.paging and tonumber(where) then
        ui:handleEvent(Event:new("GotoPage", tonumber(where)))
    else
        ui:handleEvent(Event:new("GotoPercent", remote.percentage * 100))
    end
    self:touched(remote.timestamp)
end

--- When the reader last moved; what decides which device is ahead.
function Reader:touched(at) self.ui.doc_settings:saveSetting("margin_read_at", at or os.time()) end

--- After a type change only the chapter on show is set anew until the book reloads.
function Reader:onDocumentPartiallyRerendered(first)
    if first then self.settled = { percent = self:percent(), xpointer = self.ui.rolling.xpointer } end
end

--- How far we are while page numbers mix old and new type, or nil when they can be trusted:
-- where we were before the change, plus the pages turned since.
function Reader:settledProgress()
    if not self.settled then return end
    local turned = self:currentPage() - self.ui.document:getPageFromXPointer(self.settled.xpointer)
    return math.max(0, math.min(1, self.settled.percent + turned / self:pageCount()))
end

--- The engine leaves the contents with the old type's pages until the reload: chapters would be misnamed.
function Reader:renumberContents()
    local toc = self.ui.toc
    toc:resetToc()
    toc:fillToc()
    for _, chapter in ipairs(toc.toc) do
        chapter.page = chapter.xpointer and self.ui.document:getPageFromXPointer(chapter.xpointer) or chapter.page
    end
end

function Reader:onPageUpdate(page)
    if self.settled and self.renumbered ~= self.ui.rolling.nb_partial_rerenderings then
        self.renumbered = self.ui.rolling.nb_partial_rerenderings
        self:renumberContents()
    end
    if self.ready and page and page ~= self.page then self:touched() end
    self.page = page or self.page
end

function Reader:record()
    -- Not in the library once someone else has signed in over the open book.
    if not self.book or not self.service.delivery:byBook(self.book.id) then return end
    app().books:record(self.book.id, {
        percent = self:percent(), chapter = self:chapter(),
        minutes_left = Format.minutes(self:pageCount() - self:currentPage(), self:speed() or 60), at = os.time(),
    })
end

function Reader:onCloseDocument()
    self.ready = false
    self:record()
    if self.cover then self.cover:free() end
    self.cover = nil
end

function Reader:onRequestSuspend()
    if not self.file or not self.file.hash or not self.ready then return end
    self:record()
    if self.ui.statistics then self.ui.statistics:insertDB() end
    -- After this event returns: Android waits for it before the screen goes off.
    UIManager:nextTick(function()
        if self.ui.document then Sync.push(self.service, self.ui, self.file.hash) end
    end)
end

function Reader:onResume()
    if self.ready then UIManager:scheduleIn(3, function() self:check() end) end -- Wi-Fi needs a moment
end

function Reader:onHomePressed() self:leave(); return true end

function Reader:leave()
    if self.ui.document then self.ui:onHome() end
end

--- After the reader closed and Home is up: `book` is what app.reading was.
function Reader.closed(book)
    local opened = Reader.opened
    Reader.opened, Reader.asked = false, nil
    if not opened then
        kit.ask("This book can't be opened. Remove the download, then get it again.", { { "OK" } })
        return
    end
    local service = app().service
    local file = book and service.delivery:byBook(book.id)
    if not file or not file.hash then return end
    UIManager:nextTick(function() Sync.onClosed(service, file.hash, function() app():refresh() end) end)
end

---------------------------------------------------------------------------
-- Touch
---------------------------------------------------------------------------

function Reader:setupZones()
    if not Device:isTouchDevice() then return end
    local ui = self.ui
    local gone = {}
    for id, zone in pairs(ui._zones) do
        if id:find("^readermenu") or id:find("^readerconfigmenu") or id:find("^readerfooter")
                or id == "readerhighlight_tap_select_mode" then
            table.insert(gone, zone.def)
        end
    end
    ui:unRegisterTouchZones(gone)
    local function overlay() panels().overlay(self); return true end
    local function zone(id, ges, x, y, w, h, handler, overrides)
        return { id = id, ges = ges, handler = handler, overrides = overrides,
            screen_zone = { ratio_x = x, ratio_y = y, ratio_w = w, ratio_h = h } }
    end
    local turns, swipes = { "tap_forward", "tap_backward" }, { "rolling_swipe", "paging_swipe" }
    local strip = theme.u(40) / Screen:getHeight()
    ui:registerTouchZones({
        zone("readermenu_tap", "tap", 0, 0, 1, 1/8, overlay, turns),
        zone("readerconfigmenu_tap", "tap", 1/3, 1/3, 1/3, 1/3, overlay, turns),
        zone("readerfooter_tap", "tap", 0, 1 - strip, 1/3, strip, function() self:cycleFooter(); return true end, turns),
        zone("readermenu_swipe", "swipe", 0, 0, 1, 1/8, function(ges)
            if ges.direction ~= "south" then return end
            app():quick()
            return true
        end, swipes),
        zone("readerconfigmenu_swipe", "swipe", 0, 7/8, 1, 1/8, function(ges) return ges.direction == "north" and overlay() end, swipes),
    })
end

---------------------------------------------------------------------------
-- Where we are
---------------------------------------------------------------------------

function Reader:currentPage() return self.ui.paging and self.ui.paging.current_page or self.ui.document:getCurrentPage() end
function Reader:pageCount() return self.ui.document:getPageCount() end
function Reader:percent() return self.ui.view.footer.percent_finished or 0 end
function Reader:position()
    return self.ui.rolling and self.ui.rolling.xpointer or tostring(self:currentPage())
end

function Reader:chapter(page)
    local title = self.ui.toc:getTocTitleByPage(page or self:currentPage())
    return title ~= "" and util.trim((title:gsub("%s+", " "))) or nil
end

function Reader:pagesLeft()
    local page = self:currentPage()
    return self.ui.toc:getChapterPagesLeft(page, true) or self:pageCount() - page
end

--- Seconds per page in this book, or nil until enough of it was read to tell.
function Reader:speed()
    local stats = self.ui.statistics
    if stats and (stats.book_read_pages or 0) >= 5 then return stats.avg_time end
end

function Reader:timeLeft() return Format.timeLeft(self:pagesLeft(), self:speed()) end

--- A jump the reader can take back.
function Reader:go(event, where)
    self.ui.link:addCurrentLocationToStack()
    self.ui:handleEvent(Event:new(event, where))
end

function Reader:goBack() self.ui.link:onGoBackLink() end

--- The page "Back" leads to, or nil. Starting to read from the cover leaves no place to go back to.
function Reader:cameFrom()
    local stack = self.ui.link.location_stack
    local last = stack[#stack]
    if not last then return end
    local page = last.xpointer and self.ui.document:getPageFromXPointer(last.xpointer) or last[1] and last[1].page
    if page and page > 1 and page ~= self:currentPage() then return page end
end

---------------------------------------------------------------------------
-- Cover
---------------------------------------------------------------------------

--- The cover when the first page is nothing but a picture, else false.
function Reader:coverPage()
    local document = self.ui.document
    local text = document:getTextFromXPointers(document:getPageXPointer(1), document:getPageXPointer(2))
    if text and text:find("%S") then return false end
    local image = document:getCoverPageImage()
    return image and ImageWidget:new{ image = image, width = Screen:getWidth(), height = Screen:getHeight(), scale_factor = 0 } or false
end

--- Books set their cover in the text column, off centre and never quite filling it. Ours fills the page.
function Reader:paintCover(bb, x, y)
    if not self.ui.rolling or not self.ready or self:currentPage() ~= 1 or self:pageCount() < 2 then return end
    if self.cover == nil then self.cover = self:coverPage() end
    if not self.cover then return end
    bb:paintRect(x, y, Screen:getWidth(), Screen:getHeight(), theme.white)
    self.cover:paintTo(bb, x, y)
    if self.ui.view.dogear_visible then self.ui.view.dogear:paintTo(bb, x, y) end
    return true
end

---------------------------------------------------------------------------
-- Footer
---------------------------------------------------------------------------

function Reader:footerMode() return G_reader_settings:readSetting("margin_footer") or "chapter" end

function Reader:cycleFooter()
    local mode = self:footerMode()
    for i, name in ipairs(FOOTER_MODES) do
        if name == mode then mode = FOOTER_MODES[i % #FOOTER_MODES + 1]; break end
    end
    G_reader_settings:saveSetting("margin_footer", mode)
    local h = theme.u(40)
    UIManager:setDirty(self.ui.dialog, "ui", require("ui/geometry"):new{ x = 0, y = Screen:getHeight() - h, w = Screen:getWidth(), h = h })
end

function Reader:paintFooter(bb, x, y)
    local mode = self:footerMode()
    if mode == "none" or not self.ui.rolling or not self.ready then return end
    local margins = self.ui.document:getPageMargins()
    local width = Screen:getWidth() - margins.left - margins.right
    local right = kit.text(Format.percent(self:percent()), "small", { color = theme.secondary })
    local text = mode == "time" and self:timeLeft()
        or mode == "page" and "Page " .. self:currentPage() .. " of " .. self:pageCount()
        or self:chapter() or self.ui.doc_props.display_title
    local left = kit.text(text, "small", { color = theme.secondary, width = width - right:getSize().w - theme.gap.l })
    local top = y + Screen:getHeight() - theme.u(20) - math.floor(left:getSize().h / 2)
    left:paintTo(bb, x + margins.left, top)
    right:paintTo(bb, x + margins.left + width - right:getSize().w, top)
    left:free()
    right:free()
end

---------------------------------------------------------------------------
-- Type
---------------------------------------------------------------------------

local EVENTS = { font = "SetFont", size = "SetFontSize", line_spacing = "SetLineSpace" }

--- Shows a changed default on the page at once. Defaults.set calls it.
function Reader:apply(key, value)
    local ui = self.ui
    -- Hold on to the first line of the page, not to a spot further down that a jump led to.
    -- Once per place: doing it again after each change would drift back page by page.
    if ui.rolling.xpointer ~= Reader.held then
        ui.rolling.xpointer = ui.document:getXPointer()
        Reader.held = ui.rolling.xpointer
    end
    if key == "align" then
        ui.styletweak.global_tweaks = G_reader_settings:readSetting("style_tweaks")
        ui.styletweak:updateCssText(true)
    elseif key == "margins" then
        ui.document.configurable.h_page_margins = { value, value }
        ui:handleEvent(Event:new("SetPageHorizMargins", { value, value }))
    elseif key == "bold" then
        ui:handleEvent(Event:new("SetFontBaseWeight", value and 1 or 0))
    else
        ui:handleEvent(Event:new(EVENTS[key], value))
    end
    -- KOReader forgets this while it re-renders in the background: highlights
    -- would sit on the wrong words until it is done.
    ui.view:resetHighlightBoxesCache()
end

--- PDFs and comics: cut the white edges off, or show the paper as it is.
function Reader:setTrim(on)
    G_reader_settings:saveSetting("kopt_trim_page", on and 1 or 3)
    self.ui.document.configurable.trim_page = on and 1 or 3
    self.ui:handleEvent(Event:new("PageCrop", on and "auto" or "none"))
end

return Reader
