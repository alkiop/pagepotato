--[[--
The library as the screens see it: BookOrbit's catalogue kept as one local
index (so Home and Library work offline and page instantly), joined with what is
downloaded and what the reader last recorded.

shortcut: the whole index lives in memory; page from the server past ~5000 books.
]]

local DataStorage = require("datastorage")
local Store = require("apps/margin/bookorbit/store")
local ffiUtil = require("ffi/util")

local Books = {}
Books.__index = Books

local PAGE = 100

function Books.new(service)
    local self = setmetatable({ service = service }, Books)
    self.cover_dir = DataStorage:getDataDir() .. "/margin/covers"
    self.index = Store.new({
        fs = service.ctx.fs, json = service.ctx.json, path = DataStorage:getSettingsDir() .. "/margin_library.json",
    })
    return self
end

--- Pulls the whole catalogue. Keeps the old index when any page fails.
function Books:refresh()
    local items, seen, page = {}, {}, 1
    repeat
        local body, err = self.service.catalog:books({ page = page, size = PAGE, sort = "recently_added", order = "desc" })
        if not body then return nil, err end
        for _, item in ipairs(body.items or {}) do
            if not seen[item.id] then
                seen[item.id] = true
                table.insert(items, item)
            end
        end
        page = page + 1
    until not body.hasNext or #(body.items or {}) == 0
    self.index:replace("items", items)
    self.index:save()
    self.by_id = nil
    return #items
end

--- Adds path (when downloaded), percent (0-1), finished, and the reader's last record.
function Books:decorate(item)
    local file = self.service.delivery:byBook(item.id)
    item.path = file and self.service.ctx.fs:exists(file.path) and file.path or nil
    local reading = self:reading()[tostring(item.id)]
    item.chapter, item.minutes_left = nil, nil
    item.percent = (tonumber(item.progressPercentage) or 0) / 100
    item.opened_at = item.lastReadAt
    if reading then
        item.percent, item.chapter, item.minutes_left = reading.percent, reading.chapter, reading.minutes_left
        item.opened_at = os.date("!%Y-%m-%dT%H:%M:%SZ", reading.at)
    end
    item.finished = item.readStatus == "read"
    return item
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

local function key(s) return tostring(s or ""):lower():gsub("^the ", ""):gsub("^an? ", "") end

local sorts = {
    recent = function(a, b) return (a.opened_at or a.addedAt or "") > (b.opened_at or b.addedAt or "") end,
    added = function(a, b) return (a.addedAt or "") > (b.addedAt or "") end,
    title = function(a, b) return key(a.title) < key(b.title) end,
    author = function(a, b) return key((a.authors or {})[1]):match("%S*$") < key((b.authors or {})[1]):match("%S*$") end,
    series = function(a, b) return (tonumber(a.seriesIndex) or 0) < (tonumber(b.seriesIndex) or 0) end,
}

--- opts: filter = device|finished|reading, sort, q, series, ids (set of book ids).
function Books:list(opts)
    opts = opts or {}
    local out, q = {}, opts.q and opts.q:lower()
    for _, item in ipairs(self:all()) do
        local keep = (opts.filter ~= "device" or item.path)
            and (opts.filter ~= "finished" or item.finished)
            and (opts.filter ~= "reading" or (item.percent > 0 and not item.finished))
            and (not opts.series or item.seriesName == opts.series)
            and (not opts.ids or opts.ids[item.id])
            and (not q or (item.title .. " " .. table.concat(item.authors or {}, " ") .. " "
                .. (type(item.seriesName) == "string" and item.seriesName or "")):lower():find(q, 1, true))
        if keep then table.insert(out, item) end
    end
    table.sort(out, sorts[opts.sort or "recent"])
    return out
end

function Books:coverPath(item)
    local path = self.cover_dir .. "/" .. item.id .. ".img"
    return self.service.ctx.fs:exists(path) and path or nil
end

--- Fetches missing covers one per UI tick, calling done() once if any arrived.
function Books:fetchCovers(items, done)
    local UIManager = require("ui/uimanager")
    local queue, got = {}, false
    for _, item in ipairs(items) do
        if item.hasCover and not self:coverPath(item) then table.insert(queue, item) end
    end
    if self.cover_job then UIManager:unschedule(self.cover_job) end
    local function step()
        local item = table.remove(queue, 1)
        if item then
            local ok, err = self.service.catalog:thumbnail(item.id, self.cover_dir .. "/" .. item.id .. ".img")
            got = got or ok ~= nil
            if not ok and err.transient then queue = {} end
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
