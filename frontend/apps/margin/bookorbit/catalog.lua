--[[--
Catalogue access: Home, Library and Book details data.

All routes are under /koreader/plugin/catalog and use the KOReader sync login
(docs/bookorbit-api.md, section 3.2). Responses are returned as the server
sends them (camelCase, see packages/types/src/koreader.ts upstream); this
module only adds paging helpers and the thumbnail cache.
]]

local Errors = require("apps/margin/bookorbit/errors")
local Url = require("apps/margin/bookorbit/url")

local Catalog = {}
Catalog.__index = Catalog

local BASE = "/koreader/plugin/catalog"

Catalog.READ_STATUSES = {
    unread = true, want_to_read = true, reading = true, on_hold = true, read = true, abandoned = true,
}

function Catalog.new(ctx)
    return setmetatable({ ctx = ctx }, Catalog)
end

function Catalog:get(path, query)
    return self.ctx.http:call("GET", BASE .. path, { auth = "ko", query = query })
end

function Catalog:root()
    return self:get("/root")
end

--- Home and Goals data in one answer: displayName, totalBooks, browseCounts, continueReading,
-- discover (a random dozen), readingGoal, readingStreak, readingYear, finishedThisYear, achievements.
function Catalog:dashboard()
    return self:get("/dashboard")
end

--- A dozen library books picked by the server, new ones on every call: { discover = { book, ... } }.
function Catalog:discover()
    return self:get("/dashboard/discover")
end

function Catalog:dashboardSection(section_type)
    return self:get("/dashboard/sections/" .. Url.encode(section_type))
end

--- params: page, offset, size, q, sort (name|name_desc|books), filter (reading|finished).
function Catalog:section(section, params)
    return self:get("/sections/" .. Url.encode(section), params)
end

--- params: page, offset, size, sort, order, q, readStatus, format, libraryId,
-- collectionId, smartScopeId, author, series, seriesId, buckets.
-- With params.excludeIds (a list) the query goes as POST /books/query, which
-- needs the catalogBooksQuery capability.
function Catalog:books(params)
    params = params or {}
    if type(params.excludeIds) == "table" and #params.excludeIds > 0 then
        if self.ctx.capabilities:supports("catalogBooksQuery") == false then
            return nil, Errors.new("unsupported", { message = "server lacks catalogBooksQuery" })
        end
        return self.ctx.http:call("POST", BASE .. "/books/query", { auth = "ko", body = params })
    end
    return self:get("/books", params)
end

--- Book detail including files[] (id, format, sizeBytes, downloadVariant, fileHash).
function Catalog:book(book_id, variant)
    local device = self.ctx.config:device()
    return self:get("/books/" .. tostring(book_id), { deviceId = device.id, variant = variant })
end

--- status: unread | want_to_read | reading | on_hold | read | abandoned
-- ("mark finished" is `read`).
function Catalog:setReadStatus(book_id, status)
    if not Catalog.READ_STATUSES[status] then
        return nil, Errors.new("invalid_input", { message = "unknown read status " .. tostring(status) })
    end
    return self.ctx.http:call("PUT", BASE .. "/books/" .. tostring(book_id) .. "/read-status",
        { auth = "ko", body = { status = status } })
end

--- rating: 1..5, or nil to clear.
function Catalog:setRating(book_id, rating)
    if rating ~= nil and (type(rating) ~= "number" or rating < 1 or rating > 5 or rating % 1 ~= 0) then
        return nil, Errors.new("invalid_input", { message = "rating must be 1..5 or nil" })
    end
    return self.ctx.http:call("PUT", BASE .. "/books/" .. tostring(book_id) .. "/rating",
        { auth = "ko", body = { rating = rating == nil and self.ctx.json.null or rating } })
end

--- Every genre with books in it, most books first: { { id, name, bookCount }, ... }.
-- The sync login cannot ask for genres, so this and genreBooks use the API key.
function Catalog:genres()
    return self:genrePages("GET", "/genres", function(page)
        return { query = { page = page, size = 200, sort = "bookCount", order = "desc" } }
    end)
end

--- The ids of a genre's books, newest first.
function Catalog:genreBooks(genre_id)
    local items, err = self:genrePages("POST", "/genres/" .. tostring(genre_id) .. "/books/query", function(page)
        return { body = { sort = { { field = "addedAt", dir = "desc" } }, pagination = { page = page, size = 200 } } }
    end)
    if not items then return nil, err end
    local ids = {}
    for i, book in ipairs(items) do ids[i] = book.id end
    return ids
end

-- These two count pages from 0, unlike the rest of the catalogue.
function Catalog:genrePages(method, path, opts)
    local items, page = {}, 0
    repeat
        local request = opts(page)
        request.auth = "key"
        local body, err = self.ctx.http:call(method, path, request)
        if not body then return nil, err end
        for _, item in ipairs(body.items or {}) do table.insert(items, item) end
        page = page + 1
    until #(body.items or {}) == 0 or #items >= (tonumber(body.total) or 0)
    return items
end

--- One manifest page. params: cursor, size, variant plus the /books filters.
function Catalog:manifestPage(params)
    params = params or {}
    params.deviceId = params.deviceId or self.ctx.config:device().id
    return self:get("/manifest", params)
end

--- Walks every manifest page, calling on_book(book) for each item.
-- Restarts once from the beginning when the server says restartRequired.
-- Returns { count, manifest_version } or nil, Error.
function Catalog:manifestAll(params, on_book)
    local cursor
    local count, restarts = 0, 0
    local version
    for _ = 1, 10000 do
        local query = {}
        for key, value in pairs(params or {}) do query[key] = value end
        query.cursor = cursor
        local page, err = self:manifestPage(query)
        if not page then return nil, err end
        if page.restartRequired then
            if restarts >= 1 then
                return nil, Errors.new("invalid_response", { message = "manifest keeps asking for a restart" })
            end
            restarts = restarts + 1
            cursor = nil
        else
            version = page.manifestVersion or version
            for _, book in ipairs(page.items or {}) do
                count = count + 1
                on_book(book)
            end
            if not page.hasNext or not page.nextCursor then
                return { count = count, manifest_version = version }
            end
            cursor = page.nextCursor
        end
    end
    return nil, Errors.new("invalid_response", { message = "manifest did not end" })
end

--- Downloads a cover to `path`, revalidating with the stored ETag.
-- Returns { path, changed = bool } or nil, Error. A 304 keeps the cached file.
function Catalog:thumbnail(book_id, path)
    local fs = self.ctx.fs
    local cache = self.ctx.store:ns("thumbnails")
    local key = tostring(book_id)
    local entry = cache[key]
    local headers = {}
    if entry and entry.etag and entry.path == path and fs:exists(path) then
        headers["if-none-match"] = entry.etag
    end

    local temp = path .. ".part"
    fs:mkdirp(fs:dirname(path))
    local handle, open_err = fs:open(temp, "wb")
    if not handle then return nil, Errors.new("io", { message = tostring(open_err) }) end
    local response, err = self.ctx.http:request({
        method = "GET",
        path = BASE .. "/books/" .. key .. "/thumbnail",
        auth = "ko",
        accept = "image/jpeg,image/*",
        headers = headers,
        accept_status = { 304 },
        sink = function(chunk)
            return handle:write(chunk)
        end,
    })
    handle:close()
    if not response then
        fs:remove(temp)
        return nil, err
    end
    if response.status == 304 then
        fs:remove(temp)
        return { path = path, changed = false }
    end
    local content_type = tostring(response.headers["content-type"] or "")
    if not content_type:lower():match("^%s*image/") or (fs:size(temp) or 0) == 0 then
        fs:remove(temp)
        return nil, Errors.new("invalid_response", { message = "thumbnail is not an image" })
    end
    local renamed, rename_err = fs:rename(temp, path)
    if not renamed then
        fs:remove(temp)
        return nil, Errors.new("io", { message = tostring(rename_err) })
    end
    cache[key] = { etag = response.headers["etag"], path = path }
    self.ctx.store:markDirty()
    return { path = path, changed = true }
end

return Catalog
