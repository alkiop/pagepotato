--[[--
The library as the screens see it: BookOrbit's catalogue kept as one local
index (so Home and Library work offline and page instantly), joined with what is
downloaded and what the reader last recorded.

shortcut: the whole index lives in memory; page from the server past ~5000 books.
]]

local DataStorage = require("datastorage")
local Store = require("apps/margin/bookorbit/store")
local ffiUtil = require("ffi/util")
local util = require("util")

local Books = {}
Books.__index = Books

local PAGE = 100
local RETRY = 60

function Books.new(service)
    local self = setmetatable({ service = service }, Books)
    self.cover_dir = DataStorage:getDataDir() .. "/margin/covers"
    self.index = Store.new({
        fs = service.ctx.fs, json = service.ctx.json, path = DataStorage:getSettingsDir() .. "/margin_library.json",
    })
    -- Apart from the index, so showing a description does not rewrite the whole library.
    self.details = Store.new({
        fs = service.ctx.fs, json = service.ctx.json, path = DataStorage:getSettingsDir() .. "/margin_details.json",
    })
    return self
end

--- False without Wi-Fi, and for a minute after the server failed to answer, so
-- browsing offline does not wait for one timeout after another.
function Books:reachable()
    return self.service.ctx.network.isOnline() and os.time() >= (self.retry_at or 0)
end

function Books:noteFailure(err)
    if err.transient then self.retry_at = os.time() + RETRY end
end

--- Every item of a paged book query, or nil and the error when any page fails.
function Books:pull(params)
    local items, seen, page = {}, {}, 1
    params.size = PAGE
    repeat
        params.page = page
        local body, err = self.service.catalog:books(params)
        if not body then return nil, err end
        for _, item in ipairs(body.items or {}) do
            if not seen[item.id] then
                seen[item.id] = true
                table.insert(items, item)
            end
        end
        page = page + 1
    until not body.hasNext or #(body.items or {}) == 0
    return items
end

--- Pulls the whole catalogue and who is in which collection. What fails keeps its old copy.
function Books:refresh()
    local items, err = self:pull({ sort = "recently_added", order = "desc" })
    if not items then return nil, err end
    self.retry_at = nil
    self.index:replace("items", items)
    local collections
    collections, err = self:pullCollections()
    if collections then self.index:replace("collections", collections) end
    local shelf = self.service.catalog:discover()
    if shelf then
        local ids = {}
        for i, book in ipairs(shelf.discover or {}) do ids[i] = book.id end
        self.index:replace("discover", ids)
    end
    local genres = self.service.catalog:genres()
    if genres then self.index:replace("genres", genres) end
    self.index:save()
    if not collections then return nil, err end
    return #items
end

function Books:pullCollections()
    local section, err = self.service.catalog:section("collections")
    if not section then return nil, err end
    local out = {}
    for _, entry in ipairs(section.items or {}) do
        local members = {}
        if entry.count ~= 0 then
            members, err = self:pull({ collectionId = entry.id })
            if not members then return nil, err end
        end
        local ids = {}
        for i, book in ipairs(members) do ids[i] = book.id end
        table.insert(out, { title = entry.title, ids = ids })
    end
    return out
end

--- Adds path (when downloaded), percent (0-1), finished, is_new, and the reader's last record.
function Books:decorate(item)
    local file = self.service.delivery:byBook(item.id)
    item.path = file and self.service.ctx.fs:exists(file.path) and file.path or nil
    local reading = self:reading()[tostring(item.id)]
    local queued = self.service.outbox:get("read_status:" .. item.id)
    local status = queued and queued.payload.status or item.readStatus
    item.chapter, item.minutes_left = nil, nil
    item.percent = status == "unread" and 0 or (tonumber(item.progressPercentage) or 0) / 100
    item.opened_at = item.lastReadAt
    if reading then
        item.percent, item.chapter, item.minutes_left = reading.percent, reading.chapter, reading.minutes_left
        item.opened_at = os.date("!%Y-%m-%dT%H:%M:%SZ", reading.at)
    end
    item.finished = status == "read"
    item.is_new = self.index:ns("new")[tostring(item.id)] == true
    return item
end

--- A fulfilled request is new until the first time it is opened. The entry
-- stays as false after that, so a repeated delivery does not bring it back.
function Books:markNew(id)
    local new = self.index:ns("new")
    if new[tostring(id)] == nil then
        new[tostring(id)] = true
        self.index:save()
    end
end

function Books:markOpened(id)
    local new = self.index:ns("new")
    if new[tostring(id)] ~= false then
        new[tostring(id)] = false
        self.index:save()
    end
end

--- Marks a book finished or unread, here at once and on the server now or at
-- the next sync. Unread also forgets the local position, or the book would
-- still count as being read. Returns true, or nil and the server's refusal.
function Books:setFinished(id, finished)
    local status = finished and "read" or "unread"
    local key = "read_status:" .. id
    local ok, err = nil, { transient = true }
    if self:reachable() then
        ok, err = self.service.catalog:setReadStatus(id, status)
        if not ok then self:noteFailure(err) end
    end
    if ok then
        self.service.outbox:remove(key)
        for _, item in ipairs(self.index:ns("items")) do
            if item.id == id then item.readStatus = status end
        end
        self.index:save()
    elseif err.transient then
        self.service.outbox:enqueue("read_status", key, { book_id = id, status = status })
    else
        return nil, err
    end
    if not finished then self:record(id, nil) end
    return true
end

function Books:removeDownload(id)
    local file = self.service.delivery:byBook(id)
    if not file then return true end
    return self.service.delivery:removeDownload(file.file_id)
end

--- The description as plain text: cached, or nil when it was never fetched.
function Books:description(id) return self.details:ns("descriptions")[tostring(id)] end

function Books:fetchDescription(id)
    local detail, err = self.service.catalog:book(id)
    if not detail then
        self:noteFailure(err)
        return nil, err
    end
    self.details:ns("descriptions")[tostring(id)] = Books.plainText(detail.description)
    self.details:save()
    return true
end

local NAMED = { hellip = "…", ndash = "–", eacute = "é", egrave = "è", agrave = "à", ccedil = "ç", ouml = "ö", uuml = "ü",
    auml = "ä", ntilde = "ñ", copy = "©", bull = "•" }

--- Publisher HTML (or text, or escaped HTML) to paragraphs divided by an empty line.
function Books.plainText(html)
    local text = type(html) == "string" and html or ""
    if text:find("&lt;/?%a+") and not text:find("</?%a") then text = util.htmlEntitiesToUtf8(text) end
    if text:find("</?%a") then
        text = text:gsub("<!%-%-.-%-%->", "")
        for _, tag in ipairs({ "style", "script" }) do text = text:gsub("<" .. tag .. "[^>]*>.-</" .. tag .. ">", "") end
        text = text:gsub("%s+", " ")
        text = text:gsub("<(/?)(%a%w*)[^>]*>", function(close, tag)
            tag = tag:lower()
            if tag == "br" then return "\n" end
            if tag == "li" then return close == "" and "\n• " or "" end
            if tag == "p" or tag == "div" or tag == "ul" or tag == "ol" or tag == "blockquote" or tag:find("^h%d$") then
                return "\n\n"
            end
            return ""
        end)
    end
    text = text:gsub("&(%a+);", NAMED)
    text = util.htmlEntitiesToUtf8(text):gsub("\u{00A0}", " "):gsub("\r\n?", "\n")
    text = text:gsub("[ \t]+", " "):gsub(" ?\n ?", "\n"):gsub("\n\n+", "\n\n")
    return (text:gsub("^%s+", ""):gsub("%s+$", ""))
end

--- What the reader recorded per book id: { percent, chapter, minutes_left, at }.
function Books:reading() return self.service.store:ns("reading") end

function Books:record(book_id, entry)
    self:reading()[tostring(book_id)] = entry
    self.service.store:markDirty()
    self.service.store:save()
end

function Books:all()
    local items = self.index:ns("items")
    for _, item in ipairs(items) do self:decorate(item) end
    return items
end

function Books:get(id)
    for _, item in ipairs(self.index:ns("items")) do
        if item.id == id then return self:decorate(item) end
    end
end

function Books:byPath(path)
    path = ffiUtil.realpath(path) or path
    for _, file in ipairs(self.service.delivery:entries()) do
        if (ffiUtil.realpath(file.path) or file.path) == path then return self:get(file.book_id) end
    end
end

local lower = util.stringLower

local function titleKey(book) return (lower(book.title or ""):gsub("^the ", ""):gsub("^an? ", "")) end

local function seriesOf(book) return type(book.seriesName) == "string" and book.seriesName ~= "" and book.seriesName or nil end

-- What to compare for each order; `desc` puts the largest first. Ties go by title.
local sorts = {
    recent = { desc = true, function(book) return book.opened_at or book.addedAt or "" end },
    added = { desc = true, function(book) return book.addedAt or "" end },
    title = { titleKey },
    -- By last name; books without an author go last.
    author = { function(book)
        local name = (book.authors or {})[1]
        return name and lower(name):match("%S*$") .. " " .. lower(name) or "\255"
    end },
    series = { function(book) return tonumber(book.seriesIndex) or math.huge end },
}

local function sortBooks(books, order)
    local sort = sorts[order]
    local keys = {}
    for _, book in ipairs(books) do keys[book] = { sort[1](book), titleKey(book) } end
    table.sort(books, function(a, b)
        local x, y = keys[a], keys[b]
        if x[1] ~= y[1] then
            if sort.desc then return x[1] > y[1] end
            return x[1] < y[1]
        end
        if x[2] ~= y[2] then return x[2] < y[2] end
        return a.id < b.id
    end)
    return books
end

--- opts: filter = device|cloud|finished|reading, sort, q, series, ids (set of book ids).
function Books:list(opts)
    opts = opts or {}
    local out, q = {}, opts.q and lower(opts.q)
    for _, item in ipairs(self:all()) do
        local keep = (opts.filter ~= "device" or item.path)
            and (opts.filter ~= "cloud" or not item.path)
            and (opts.filter ~= "finished" or item.finished)
            and (opts.filter ~= "reading" or (item.percent > 0 and not item.finished))
            and (not opts.series or item.seriesName == opts.series)
            and (not opts.ids or opts.ids[item.id])
            and (not q or lower(table.concat({ item.title or "", table.concat(item.authors or {}, " "), seriesOf(item) or "" }, "\n"))
                :find(q, 1, true))
        if keep then table.insert(out, item) end
    end
    return sortBooks(out, opts.sort or "recent")
end

--- The server's picks as of the last sync, in its order.
function Books:discover()
    local by_id, out = {}, {}
    for _, item in ipairs(self:all()) do by_id[item.id] = item end
    for _, id in ipairs(self.index:ns("discover")) do table.insert(out, by_id[id]) end
    return out
end

--- { id, name, bookCount } per genre, largest first, as of the last sync.
function Books:genres() return self.index:ns("genres") end

--- The books of a genre as a set of ids: asked for each time, from the last answer when offline.
function Books:genreIds(id)
    local cache = self.index:ns("genre_books")
    local list, err = cache[tostring(id)], { kind = "network", transient = true }
    if self:reachable() then
        local fresh
        fresh, err = self.service.catalog:genreBooks(id)
        if fresh then
            list = fresh
            cache[tostring(id)] = fresh
            self.index:save()
        else
            self:noteFailure(err)
        end
    end
    if not list then return nil, err end
    local ids = {}
    for _, book_id in ipairs(list) do ids[book_id] = true end
    return ids
end

--- { title, count, ids (a set) } per collection, by name. Works offline.
function Books:collections()
    local out, here = {}, {}
    for _, item in ipairs(self.index:ns("items")) do here[item.id] = true end
    for _, collection in ipairs(self.index:ns("collections")) do
        local entry = { title = collection.title, count = 0, ids = {} }
        for _, id in ipairs(collection.ids) do
            if here[id] then entry.ids[id], entry.count = true, entry.count + 1 end
        end
        table.insert(out, entry)
    end
    table.sort(out, function(a, b) return titleKey(a) < titleKey(b) end)
    return out
end

--- { title, series, count } per series, by name.
function Books:series()
    local out, by_name = {}, {}
    for _, item in ipairs(self.index:ns("items")) do
        local name = seriesOf(item)
        if name then
            if not by_name[name] then
                by_name[name] = { title = name, series = name, count = 0 }
                table.insert(out, by_name[name])
            end
            by_name[name].count = by_name[name].count + 1
        end
    end
    table.sort(out, function(a, b) return titleKey(a) < titleKey(b) end)
    return out
end

--- The reader's requests as last seen, newest first, without the cancelled ones.
function Books:requests()
    local out = {}
    for _, item in ipairs(self.index:ns("requests")) do
        if item.status ~= "cancelled" then table.insert(out, item) end
    end
    return out
end

--- Forgets the library of the account that signed out. Downloads stay.
function Books:clear()
    for name in pairs(self.index.data) do self.index:replace(name, {}) end
    self.index:save()
    for name in pairs(self.details.data) do self.details:replace(name, {}) end
    self.details:save()
    if require("libs/libkoreader-lfs").attributes(self.cover_dir, "mode") == "directory" then
        ffiUtil.purgeDir(self.cover_dir)
    end
end

--- Shows a request as BookOrbit last answered, if it is one of the reader's.
function Books:updateRequest(item)
    local items = {}
    for i, other in ipairs(self:requests()) do items[i] = other.id == item.id and item or other end
    self:setRequests(items)
end

function Books:setRequests(items)
    self.index:replace("requests", items)
    self.index:save()
end

function Books:coverPath(item)
    local path = self.cover_dir .. "/" .. item.id .. ".jpg"
    return self.service.ctx.fs:exists(path) and path or nil
end

--- Fetches missing covers one per UI tick, calling done() once if any arrived.
function Books:fetchCovers(items, done)
    local UIManager = require("ui/uimanager")
    if not self:reachable() or self.service.ctx.network.isMetered() then return end
    local queue, got = {}, false
    for _, item in ipairs(items) do
        if item.hasCover and not self:coverPath(item) then table.insert(queue, item) end
    end
    if self.cover_job then UIManager:unschedule(self.cover_job) end
    local function step()
        local item = table.remove(queue, 1)
        if item then
            local ok, err = self.service.catalog:thumbnail(item.id, self.cover_dir .. "/" .. item.id .. ".jpg")
            got = got or ok ~= nil
            if not ok and err.transient then
                queue = {}
                self:noteFailure(err)
            end
        end
        if #queue > 0 then return UIManager:scheduleIn(0.05, step) end
        self.cover_job = nil
        if got then done() end
    end
    if #queue > 0 then
        self.cover_job = step
        UIManager:scheduleIn(0.1, step)
    end
end

return Books
