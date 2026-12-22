--[[--
Book delivery: downloads, resume, verification and the local library map.

Download route: GET /koreader/plugin/catalog/files/:fileId/download?variant=...
(docs/bookorbit-api.md, section 3.3). With a `variant` query the server serves
the file through its delivery-artifact path, which adds `X-BookOrbit-File-Hash`
(KOReader partial MD5 of the bytes), an `ETag`, and Range / If-Range support.
Margin always asks for a variant when the server advertises
readAloudDeliveryVariants, and downloads in ranged chunks so an interrupted
transfer resumes from the last complete chunk instead of starting over.

Every chunk lands in a segment file first and is appended to `<dest>.part`
only once the response is known to be a 206 for the right range. The finished
part is hashed, checked against the server's hash and size, and renamed into
place, so a half-written file never sits where a complete one is expected.

The local library map links bookId <-> fileId <-> local path <-> partial MD5.

Connectivity policy (CLAUDE.md section 8) is M5 work. This module exposes the
size of every download and calls `ctx.policy.allowDownload(info)` before any
transfer; returning false, reason defers it with an Error of kind `deferred`.
]]

local Errors = require("apps/margin/bookorbit/errors")

local Delivery = {}
Delivery.__index = Delivery

Delivery.CHUNK_BYTES = 4 * 1024 * 1024
local COPY_BLOCK = 64 * 1024

-- Formats KOReader reads, in the order Margin prefers them.
Delivery.FORMAT_PREFERENCE = { "epub", "kepub", "azw3", "mobi", "fb2", "pdf", "djvu", "cbz", "cbr", "txt" }

function Delivery.new(ctx)
    return setmetatable({ ctx = ctx }, Delivery)
end

---------------------------------------------------------------------------
-- Library map
---------------------------------------------------------------------------

function Delivery:library()
    local library = self.ctx.store:ns("library")
    if type(library.files) ~= "table" then library.files = {} end
    return library.files
end

--- entry: book_id, file_id, path, hash, size, format, variant
function Delivery:record(entry)
    local files = self:library()
    entry.downloaded_at = entry.downloaded_at or self.ctx.clock.now()
    files[tostring(entry.file_id)] = entry
    self.ctx.store:markDirty()
    self.ctx.store:save()
    return entry
end

function Delivery:forget(file_id)
    self:library()[tostring(file_id)] = nil
    self.ctx.store:markDirty()
    self.ctx.store:save()
end

function Delivery:byFile(file_id)
    return self:library()[tostring(file_id)]
end

local function findBy(files, field, value)
    if value == nil then return nil end
    for _, entry in pairs(files) do
        if entry[field] == value then return entry end
    end
end

function Delivery:byHash(hash) return findBy(self:library(), "hash", hash) end
function Delivery:byBook(book_id) return findBy(self:library(), "book_id", tonumber(book_id)) end
function Delivery:byPath(path) return findBy(self:library(), "path", path) end

--- Every local file the service knows about, as a list.
function Delivery:entries()
    local list = {}
    for _, entry in pairs(self:library()) do table.insert(list, entry) end
    table.sort(list, function(a, b) return tostring(a.file_id) < tostring(b.file_id) end)
    return list
end

--- Removes a downloaded book from the device (keeps reading data on the server).
function Delivery:removeDownload(file_id)
    local entry = self:byFile(file_id)
    if not entry then return nil, Errors.new("not_found", { message = "not downloaded" }) end
    if entry.path and self.ctx.fs:exists(entry.path) then
        local ok, err = self.ctx.fs:remove(entry.path)
        if not ok then return nil, Errors.new("io", { message = tostring(err) }) end
    end
    self:forget(file_id)
    return true
end

---------------------------------------------------------------------------
-- Choosing what and where
---------------------------------------------------------------------------

--- Picks the readable file of a catalogue book detail. The server marks one
-- file `primary` and the book's other formats `content`.
function Delivery.pickFile(detail)
    local files = {}
    for _, file in ipairs(detail and detail.files or {}) do
        if (file.role == "primary" or file.role == "content") and file.durationSeconds == nil then
            table.insert(files, file)
        end
    end
    for _, format in ipairs(Delivery.FORMAT_PREFERENCE) do
        local match
        for _, file in ipairs(files) do
            if tostring(file.format):lower() == format and (not match or file.role == "primary") then match = file end
        end
        if match then return match end
    end
    return nil
end

local function sanitize(text)
    text = tostring(text or ""):gsub("[%c/\\:%*%?\"<>|]", " "):gsub("%s+", " ")
    text = text:gsub("^[%s%.]+", ""):gsub("[%s%.]+$", "")
    -- Cut between characters: half a UTF-8 sequence is not a valid file name on Android.
    if #text > 120 then text = text:sub(1, 121):gsub("[\192-\255]?[\128-\191]*$", ""):sub(1, 120) end
    return text
end

--- Margin's own layout: <download_dir>/<Author> - <Title>.<ext>. The server's
-- `devicePath` is ignored so the layout does not depend on server settings.
function Delivery:defaultPath(book, file)
    local dir = self.ctx.download_dir
    if not dir then return nil end
    local author = book and book.authors and book.authors[1]
    local title = sanitize(book and book.title)
    if title == "" then title = "Book " .. tostring(book and book.id or file.id) end
    local name = author and (sanitize(author) .. " - " .. title) or title
    local ext = tostring(file.format or "epub"):lower()
    local path = dir .. "/" .. name .. "." .. ext
    local existing = self:byPath(path)
    if self.ctx.fs:exists(path) and not (existing and existing.file_id == file.id) then
        path = dir .. "/" .. name .. " (" .. tostring(file.id) .. ")." .. ext
    end
    return path
end

--- The size the policy should judge. sizeBytes is null for variants the server
-- builds on request; then the stored source size is the best estimate.
function Delivery.sizeOf(file)
    return tonumber(file.sizeBytes) or tonumber(file.sourceSizeBytes)
end

---------------------------------------------------------------------------
-- Transfer
---------------------------------------------------------------------------

local function copyAppend(fs, from, to, truncate)
    local input = fs:open(from, "rb")
    if not input then return nil, "cannot read segment" end
    local output = fs:open(to, truncate and "wb" or "ab")
    if not output then
        input:close()
        return nil, "cannot write part"
    end
    while true do
        local block = input:read(COPY_BLOCK)
        if not block then break end
        local ok, err = output:write(block)
        if not ok then
            input:close()
            output:close()
            return nil, err
        end
    end
    output:flush()
    output:close()
    input:close()
    return true
end

function Delivery:resumeState(file_id)
    local downloads = self.ctx.store:ns("downloads")
    return downloads[tostring(file_id)]
end

function Delivery:setResumeState(file_id, state)
    local downloads = self.ctx.store:ns("downloads")
    downloads[tostring(file_id)] = state
    self.ctx.store:markDirty()
    self.ctx.store:save()
end

--- Downloads one file.
-- spec: book_id, file (catalogue file entry: id, format, sizeBytes,
-- downloadVariant, fileHash), path (optional; defaults to defaultPath), book
-- (optional detail, for the default path), variant (optional override),
-- on_progress(received, total) (optional), force (ignore the policy).
-- Returns { path, hash, size, file_id, book_id, already = bool } or nil, Error.
function Delivery:download(spec)
    local fs = self.ctx.fs
    local file = spec.file
    if type(file) ~= "table" or not file.id then
        return nil, Errors.new("invalid_input", { message = "download needs a catalogue file entry" })
    end
    local book_id = tonumber(spec.book_id)
    local dest = spec.path or self:defaultPath(spec.book or { id = book_id }, file)
    if not dest then
        return nil, Errors.new("not_configured", { message = "no download directory" })
    end
    local size_hint = Delivery.sizeOf(file)

    local policy = self.ctx.policy
    if not spec.force and policy and policy.allowDownload then
        local allowed, reason = policy.allowDownload({
            book_id = book_id, file_id = file.id, size_bytes = size_hint, format = file.format,
        })
        if not allowed then
            return nil, Errors.new("deferred", { message = reason or "download deferred", reason = reason })
        end
    end

    -- Already here and intact: nothing to do.
    local existing = self:byFile(file.id)
    if existing and existing.path == dest and fs:exists(dest)
            and (not file.fileHash or existing.hash == file.fileHash) then
        return { path = dest, hash = existing.hash, size = existing.size, file_id = file.id, book_id = book_id, already = true }
    end

    local variant = spec.variant
    if variant == nil and self.ctx.capabilities:supports("readAloudDeliveryVariants") then
        variant = file.downloadVariant or "original"
    end
    local ranged = variant ~= nil

    fs:mkdirp(fs:dirname(dest))
    local part = dest .. ".part"
    local segment = dest .. ".seg"
    local state = self:resumeState(file.id)
    if not state or state.part ~= part or state.variant ~= variant or not fs:exists(part) then
        fs:remove(part)
        state = { part = part, variant = variant }
    end
    local offset = (state.etag and fs:size(part)) or 0
    if offset == 0 then fs:remove(part) end

    local server_hash = state.hash
    local total = state.total
    local restarted = false

    while true do
        if total and offset >= total then break end
        local headers = {}
        if ranged then
            headers["range"] = "bytes=" .. offset .. "-" .. (offset + Delivery.CHUNK_BYTES - 1)
            if state.etag then headers["if-range"] = state.etag end
        end
        local handle, open_err = fs:open(segment, "wb")
        if not handle then return nil, Errors.new("io", { message = tostring(open_err) }) end
        local received = 0
        local response, err = self.ctx.http:request({
            method = "GET",
            path = "/koreader/plugin/catalog/files/" .. tostring(file.id) .. "/download",
            query = { variant = variant, selection = file.selection },
            auth = "ko",
            accept = "application/octet-stream",
            headers = headers,
            timeout = self.ctx.http.TIMEOUT and self.ctx.http.TIMEOUT.file or nil,
            sink = function(chunk)
                received = received + #chunk
                if spec.on_progress then pcall(spec.on_progress, offset + received, total or size_hint) end
                return handle:write(chunk)
            end,
        })
        handle:close()

        if not response then
            fs:remove(segment)
            if err and err.status == 416 and not restarted then
                restarted = true
                fs:remove(part)
                state = { part = part, variant = variant }
                offset, total, server_hash = 0, nil, nil
                self:setResumeState(file.id, state)
            else
                self:setResumeState(file.id, state)
                return nil, err
            end
        else
            local length = tonumber(response.headers["content-length"])
            if length and length ~= received then
                fs:remove(segment)
                self:setResumeState(file.id, state)
                return nil, Errors.new("size_mismatch", { transient = true, message = "connection cut short" })
            end
            server_hash = response.headers["x-bookorbit-file-hash"] or server_hash
            if response.status == 206 then
                local first, last, whole = tostring(response.headers["content-range"] or "")
                    :match("^bytes (%d+)%-(%d+)/(%d+)$")
                first, last, whole = tonumber(first), tonumber(last), tonumber(whole)
                if not first or first ~= offset or last - first + 1 ~= received then
                    fs:remove(segment)
                    fs:remove(part)
                    self:setResumeState(file.id, nil)
                    return nil, Errors.new("invalid_response", { message = "unexpected content range" })
                end
                local ok, copy_err = copyAppend(fs, segment, part, offset == 0)
                fs:remove(segment)
                if not ok then return nil, Errors.new("io", { message = tostring(copy_err) }) end
                offset = last + 1
                total = whole
                state.etag = response.headers["etag"] or state.etag
                state.total = total
                state.hash = server_hash
                self:setResumeState(file.id, state)
            else
                -- A 200 is the whole file: the server ignored the range, or the
                -- If-Range ETag no longer matched because the file changed.
                fs:remove(part)
                local renamed = fs:rename(segment, part)
                if not renamed then return nil, Errors.new("io", { message = "cannot move segment" }) end
                offset = received
                total = received
                break
            end
        end
    end

    local size = fs:size(part) or 0
    if size == 0 then
        fs:remove(part)
        self:setResumeState(file.id, nil)
        return nil, Errors.new("invalid_response", { message = "empty download" })
    end
    if total and size ~= total then
        fs:remove(part)
        self:setResumeState(file.id, nil)
        return nil, Errors.new("size_mismatch", { message = "expected " .. total .. " bytes, got " .. size })
    end
    local hash = fs:partialMD5(part, self.ctx.md5_stream)
    local expected = server_hash or (variant == file.downloadVariant and file.fileHash) or nil
    if expected and hash ~= tostring(expected):lower() then
        fs:remove(part)
        self:setResumeState(file.id, nil)
        return nil, Errors.new("hash_mismatch", { message = "downloaded file does not match the server's hash" })
    end
    local renamed, rename_err = fs:rename(part, dest)
    if not renamed then
        return nil, Errors.new("io", { message = tostring(rename_err) })
    end
    self:setResumeState(file.id, nil)
    self:record({
        book_id = book_id, file_id = file.id, path = dest, hash = hash, size = size,
        format = file.format, variant = variant,
    })
    return { path = dest, hash = hash, size = size, file_id = file.id, book_id = book_id, already = false }
end

--- Fetches a book's detail, picks its readable file and downloads it.
function Delivery:downloadBook(book_id, opts)
    opts = opts or {}
    local detail, err = self.ctx.catalog:book(book_id)
    if not detail then return nil, err end
    local file = Delivery.pickFile(detail)
    if not file then
        return nil, Errors.new("unsupported", { message = "This book has no format Potato can open." })
    end
    return self:download({
        book_id = book_id, file = file, book = detail, path = opts.path,
        on_progress = opts.on_progress, force = opts.force,
    })
end

return Delivery
