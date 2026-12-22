--[[--
Two-way highlight and note exchange with BookOrbit.

Protocol (docs/bookorbit-api.md, section 3.5):
1. POST /koreader/plugin/annotations/exchange with the device's full key list
   (for deletion detection) and its changes since the upload watermark, in
   chunks of 50.
2. The answer carries `toApply` {add, edit, delete}: highlights made on the web
   or iOS, already converted to KOReader positions. Apply them locally.
3. POST /koreader/plugin/annotations/exchange-ack with what landed, so the
   server marks entries delivered only once they are really on the device.
4. Repeat while `more` is true (bounded).

An annotation's identity key is md5(datetime .. "|" .. pos0).

Ported from the official plugin's bookorbit_annotations.lua and
bookorbit_sidecar.lua (AGPL-3.0, (c) BookOrbit contributors): normalisation,
watermarks, the note-edit record (KOReader does not restamp a rewritten note),
the applied-copy record (so a server change is not echoed back), chunking and
the ack loop. Applying changes is injected: `applyToList` here covers closed
books (KOReader-shaped annotation tables, like a sidecar); the open-book
applier that verifies positions against crengine belongs to the reader (M3).
]]

local Annotations = {}
Annotations.__index = Annotations

Annotations.MAX_KEYS_PER_BOOK = 5000
Annotations.MAX_PULL_ROUNDS = 10
Annotations.UPLOAD_CHUNK = 50
Annotations.PENDING_CHUNK = 500

local ALLOWED_DRAWERS = { lighten = true, underscore = true, strikeout = true, invert = true }

function Annotations.new(ctx)
    return setmetatable({ ctx = ctx }, Annotations)
end

function Annotations:buildKey(datetime, pos0)
    return self.ctx.md5(datetime .. "|" .. pos0)
end

local function isDeviceDatetime(value)
    return type(value) == "string" and value:match("^%d%d%d%d%-%d%d%-%d%d %d%d:%d%d:%d%d$") ~= nil
end

local function truncate(value, max_len)
    if type(value) ~= "string" then return nil end
    if #value > max_len then return value:sub(1, max_len) end
    return value
end

-- PDF positions are tables; serialised by hand so the key stays stable.
local function serializePos(pos)
    if type(pos) == "string" then return pos, "xpointer" end
    if type(pos) == "table" and type(pos.page) == "number" then
        return string.format('{"page":%d,"x":%.2f,"y":%.2f}', pos.page, tonumber(pos.x) or 0, tonumber(pos.y) or 0), "pdf"
    end
    return nil
end
Annotations.serializePos = serializePos

local function djb2(text)
    local hash = 5381
    for index = 1, #text do
        hash = (hash * 33 + text:byte(index)) % 4294967296
    end
    return hash
end

local function entryHash(entry)
    local pos0 = entry.pos0 or ""
    return djb2(entry.datetime .. "|" .. #pos0 .. "|" .. pos0:sub(1, 24) .. "|" .. pos0:sub(-24)
        .. "|" .. (entry.datetimeUpdated or "") .. "|" .. (entry.note or ""))
end

--- KOReader annotation list -> wire entries, max effective datetime and a
-- change signature. Position-only bookmarks (drawer == nil) are skipped.
function Annotations.normalize(raw)
    local list, max_datetime = {}, ""
    local sum, mix = 0, 0
    for _, a in ipairs(raw or {}) do
        if not a.bookorbit_pending_verification and ALLOWED_DRAWERS[a.drawer] and isDeviceDatetime(a.datetime) then
            local pos0, pos_format = serializePos(a.pos0)
            if pos0 then
                local entry = {
                    datetime = a.datetime,
                    datetimeUpdated = isDeviceDatetime(a.datetime_updated) and a.datetime_updated or nil,
                    drawer = a.drawer,
                    color = truncate(a.color, 30),
                    text = truncate(a.text, 10000),
                    note = truncate(a.note, 5000),
                    chapter = truncate(a.chapter, 500),
                    pageno = type(a.pageno) == "number" and math.floor(a.pageno) or nil,
                    posFormat = pos_format,
                    pos0 = truncate(pos0, 4000),
                    pos1 = truncate((serializePos(a.pos1)), 4000),
                }
                table.insert(list, entry)
                local effective = entry.datetimeUpdated or entry.datetime
                if effective > max_datetime then max_datetime = effective end
                local hash = entryHash(entry)
                sum = (sum + hash) % 4294967296
                mix = (mix + hash * (hash % 8191 + 1)) % 4294967296
            end
        end
    end
    return list, max_datetime, string.format("%d:%s:%d:%d", #list, max_datetime, sum, mix)
end

---------------------------------------------------------------------------
-- Per-book state (kept in the store's "books" namespace, keyed by hash)
---------------------------------------------------------------------------

function Annotations:bookState(hash)
    local books = self.ctx.store:ns("books")
    local book = books[hash]
    if type(book) ~= "table" then
        book = {}
        books[hash] = book
    end
    return book
end

local function readWatermark(book, device_now)
    local watermark = book.annWatermark or ""
    if watermark > device_now then
        watermark = ""
        book.annWatermark = ""
    end
    return watermark
end

local function advanceWatermark(book, ann_max_datetime, device_now)
    if not ann_max_datetime or ann_max_datetime == "" then return end
    local advance = ann_max_datetime
    if advance > device_now then advance = device_now end
    if advance > (book.annWatermark or "") then book.annWatermark = advance end
end

function Annotations:noteEditedSince(book, annotation)
    local hashes = book.annNoteHashes
    if type(hashes) ~= "table" or not annotation.note then return false end
    local remembered = hashes[self:buildKey(annotation.datetime, annotation.pos0)]
    return remembered ~= nil and remembered ~= djb2(annotation.note)
end

function Annotations:rememberNotes(book, normalized, at)
    if #normalized > Annotations.MAX_KEYS_PER_BOOK then
        book.annNoteHashes = nil
        book.annNotesAt = nil
        return
    end
    local hashes = {}
    for _, annotation in ipairs(normalized) do
        if annotation.note then
            hashes[self:buildKey(annotation.datetime, annotation.pos0)] = djb2(annotation.note)
        end
    end
    book.annNoteHashes = hashes
    book.annNotesAt = at
end

local function pruneApplied(book)
    local applied = book.annApplied
    if type(applied) ~= "table" then return end
    local watermark = book.annWatermark or ""
    local kept = 0
    for key, stamp in pairs(applied) do
        if stamp <= watermark then applied[key] = nil else kept = kept + 1 end
    end
    if kept == 0 then book.annApplied = nil end
end

function Annotations:rememberApplied(book, stamps)
    if not stamps or #stamps == 0 then return end
    local applied = type(book.annApplied) == "table" and book.annApplied or {}
    local count = 0
    for _ in pairs(applied) do count = count + 1 end
    for _, entry in ipairs(stamps) do
        if applied[entry.key] == nil then count = count + 1 end
        applied[entry.key] = entry.stamp
    end
    book.annApplied = count <= Annotations.MAX_KEYS_PER_BOOK and applied or nil
    pruneApplied(book)
end

function Annotations:isAppliedCopy(book, annotation, effective)
    local applied = book.annApplied
    if type(applied) ~= "table" then return false end
    return applied[self:buildKey(annotation.datetime, annotation.pos0)] == effective
end

local function hasPending(to_apply)
    return to_apply and (#(to_apply.add or {}) > 0 or #(to_apply.edit or {}) > 0 or #(to_apply.delete or {}) > 0)
end

---------------------------------------------------------------------------
-- Server calls
---------------------------------------------------------------------------

--- Which of these books have server-side changes waiting for this device.
-- Returns a set { hash = true } or nil, Error.
function Annotations:pending(hashes)
    local result = {}
    for start = 1, #hashes, Annotations.PENDING_CHUNK do
        local chunk = {}
        for index = start, math.min(#hashes, start + Annotations.PENDING_CHUNK - 1) do
            table.insert(chunk, hashes[index])
        end
        local body, err = self.ctx.http:call("POST", "/koreader/plugin/annotations/pending", {
            auth = "ko", body = self.ctx.config:withDevice({ hashes = chunk }),
        })
        if not body then return nil, err end
        for _, hash in ipairs(body.pending or {}) do result[hash] = true end
    end
    return result
end

--- Full exchange for one book.
-- opts:
--   hash: partial MD5 of the book file
--   annotations: the KOReader annotation list (raw), or `normalized` (wire entries)
--   apply(to_apply) -> applied, deleted, stamps (optional; without it server
--     changes stay pending on the server and are reported in `remote_pending`)
--   keys_complete: false when the local list is known to be partial (default true)
--   sidecar_state: "known" | "new" | nil (see docs/bookorbit-api.md 3.5)
--   captured_at: unix time the list was read (default now)
-- Returns { uploaded, applied, deleted, failed, unverified, had_errors,
--   incompatible, remote_pending } or nil, Error. An unmatched hash returns
--   nil, Error{kind = "not_found", reason = "unmatched"}.
function Annotations:exchange(opts)
    local ctx = self.ctx
    local hash = opts.hash
    local book = self:bookState(hash)
    if book.positionIncompatible then
        return { uploaded = 0, applied = 0, deleted = 0, failed = 0, unverified = 0, had_errors = false, incompatible = true }
    end

    local normalized, ann_max, signature = opts.normalized, opts.max_datetime, opts.signature
    if not normalized then
        normalized, ann_max, signature = Annotations.normalize(opts.annotations)
    end

    local keys = {}
    for _, a in ipairs(normalized) do
        table.insert(keys, { k = self:buildKey(a.datetime, a.pos0), dt = a.datetime })
    end
    local keys_complete = opts.keys_complete ~= false and #keys <= Annotations.MAX_KEYS_PER_BOOK
    local sidecar_state = opts.sidecar_state
    if sidecar_state ~= nil and ctx.capabilities:supports("sidecarState") ~= true then
        -- An older server would read a new sidecar's empty key list as "the
        -- reader deleted everything", so it goes out as incomplete instead.
        if sidecar_state == "new" then keys_complete = false end
        sidecar_state = nil
    end
    if not keys_complete then keys = {} end

    local device_now = ctx.clock.date("%Y-%m-%d %H:%M:%S")
    local watermark = readWatermark(book, device_now)
    local captured_at = opts.captured_at and ctx.clock.date("%Y-%m-%d %H:%M:%S", opts.captured_at) or device_now
    if captured_at > device_now then captured_at = device_now end
    local older_list = book.annNotesAt ~= nil and captured_at < book.annNotesAt

    local delta = {}
    for _, annotation in ipairs(normalized) do
        local effective = annotation.datetimeUpdated or annotation.datetime
        if not older_list and self:noteEditedSince(book, annotation)
                and effective <= (book.annNotesAt or watermark) then
            local change = {}
            for field, value in pairs(annotation) do change[field] = value end
            change.datetimeUpdated = captured_at
            table.insert(delta, change)
        elseif effective > watermark and not self:isAppliedCopy(book, annotation, effective) then
            table.insert(delta, annotation)
        end
    end

    local result = { uploaded = 0, applied = 0, deleted = 0, failed = 0, unverified = 0, had_errors = false }
    local response
    local first = true
    local cursor = 1
    repeat
        local chunk = {}
        while cursor <= #delta and #chunk < Annotations.UPLOAD_CHUNK do
            table.insert(chunk, delta[cursor])
            cursor = cursor + 1
        end
        local body, err = ctx.http:call("POST", "/koreader/plugin/annotations/exchange", {
            auth = "ko",
            body = ctx.config:withDevice({ books = { {
                hash = hash,
                keys = first and keys or {},
                keysComplete = first and keys_complete or false,
                sidecarState = first and sidecar_state or nil,
                changes = chunk,
            } } }),
        })
        if not body then
            ctx.store:markDirty()
            return nil, err
        end
        for _, unmatched in ipairs(body.unmatched or {}) do
            if unmatched == hash then
                book.unmatched = true
                ctx.store:markDirty()
                return nil, require("apps/margin/bookorbit/errors").new("not_found", { reason = "unmatched" })
            end
        end
        for _, incompatible in ipairs(body.positionIncompatible or {}) do
            if incompatible == hash then
                book.positionIncompatible = true
                ctx.store:markDirty()
                result.incompatible = true
                return result
            end
        end
        response = body.results and body.results[1] or nil
        if response and response.bookId then book.bookId = response.bookId end
        result.uploaded = result.uploaded + #chunk
        first = false
    until cursor > #delta

    book.unmatched = nil
    advanceWatermark(book, ann_max, device_now)
    pruneApplied(book)
    if not older_list then self:rememberNotes(book, normalized, captured_at) end

    local pull_complete = true
    if response and hasPending(response.toApply) and not opts.apply then
        result.remote_pending = { to_apply = response.toApply, more = response.more == true }
        pull_complete = false
    end

    local rounds = 0
    while opts.apply and response and hasPending(response.toApply) do
        if rounds >= Annotations.MAX_PULL_ROUNDS then
            pull_complete = false
            break
        end
        rounds = rounds + 1
        local applied, deleted, stamps = opts.apply(response.toApply)
        applied, deleted = applied or {}, deleted or {}
        for _, entry in ipairs(applied) do
            if entry.status == "failed" then result.failed = result.failed + 1
            else
                result.applied = result.applied + 1
                if entry.verified == false then result.unverified = result.unverified + 1 end
            end
        end
        for _, entry in ipairs(deleted) do
            if entry.status == "applied" then result.deleted = result.deleted + 1 end
        end
        local ack, ack_err = ctx.http:call("POST", "/koreader/plugin/annotations/exchange-ack", {
            auth = "ko",
            body = ctx.config:withDevice({ books = { { hash = hash, applied = applied, deleted = deleted } } }),
        })
        if not ack then
            result.had_errors = true
            result.ack_error = ack_err
            pull_complete = false
            break
        end
        self:rememberApplied(book, stamps)
        if not response.more then break end
        local body, err = ctx.http:call("POST", "/koreader/plugin/annotations/exchange", {
            auth = "ko",
            body = ctx.config:withDevice({ books = { { hash = hash, keys = {}, keysComplete = false, changes = {} } } }),
        })
        if not body then
            result.had_errors = true
            result.follow_up_error = err
            pull_complete = false
            break
        end
        response = body.results and body.results[1] or nil
    end

    if pull_complete and keys_complete and not result.had_errors and result.failed == 0 and result.unverified == 0 then
        book.annSignature = signature
        book.annExchangedAt = ctx.clock.now()
    end
    ctx.store:markDirty()
    return result
end

---------------------------------------------------------------------------
-- Applying server changes to a KOReader-shaped annotation list (closed books)
---------------------------------------------------------------------------

local function normalizeText(text)
    if type(text) ~= "string" then return "" end
    return (text:gsub("%s+", " "):gsub("^%s+", ""):gsub("%s+$", ""))
end

local function normalizePos(pos)
    if type(pos) ~= "string" then return "" end
    return (pos:gsub("^%s+", ""):gsub("%s+$", ""))
end

local function sameRangeAndText(annotation, entry)
    local text = normalizeText(entry.text)
    if text == "" or normalizePos(entry.pos0) == "" then return false end
    if normalizeText(annotation.text) ~= text then return false end
    if normalizePos(annotation.pos0) ~= normalizePos(entry.pos0) then return false end
    local pos1 = normalizePos(entry.pos1)
    if pos1 ~= "" and normalizePos(annotation.pos1) ~= pos1 then return false end
    return true
end

-- Finds the local annotation a server entry refers to: a unique datetime first,
-- then the same range and text. Every entry of a batch is a different server
-- row, so an annotation claimed by one entry never matches another.
local function find(list, entry, claims)
    local datetime = entry.datetime
    if type(datetime) == "string" and datetime ~= "" then
        local found_index, count = nil, 0
        for index, annotation in ipairs(list) do
            if annotation.datetime == datetime then
                count = count + 1
                found_index = index
            end
        end
        if count == 1 and (claims[list[found_index]] == nil or claims[list[found_index]] == entry) then
            return found_index, list[found_index]
        end
    end
    for index, annotation in ipairs(list) do
        if sameRangeAndText(annotation, entry) and (claims[annotation] == nil or claims[annotation] == entry) then
            return index, annotation
        end
    end
end

local function ack(entry, fields)
    return {
        serverId = entry.serverId,
        version = entry.version,
        status = fields.failed and "failed" or "applied",
        verified = fields.verified or false,
        corrected = false,
        pos0 = fields.pos0,
        pos1 = fields.pos1,
        pageno = fields.pageno,
        datetimeUpdated = entry.datetimeUpdated,
    }
end

--- Applies `to_apply` to `list` (mutated in place). New and edited entries are
-- marked `bookorbit_pending_verification` and acked unverified, like the
-- official plugin's sidecar path: the reader verifies them on the next open.
-- Returns applied (ack list), deleted (ack list), stamps, touched.
function Annotations:applyToList(list, to_apply)
    local applied, deleted, stamps = {}, {}, {}
    local claims = {}
    local touched = 0
    local function stamp(annotation)
        local pos0 = type(annotation.pos0) == "string" and annotation.pos0 or serializePos(annotation.pos0)
        if type(annotation.datetime) == "string" and pos0 then
            table.insert(stamps, {
                key = self:buildKey(annotation.datetime, pos0),
                stamp = annotation.datetime_updated or annotation.datetime,
            })
        end
    end

    for _, entry in ipairs(to_apply.add or {}) do
        if entry.posFormat ~= "xpointer" then
            table.insert(applied, ack(entry, { failed = true }))
        else
            local _, existing = find(list, entry, claims)
            if existing then
                existing.datetime = entry.datetime or existing.datetime
                existing.datetime_updated = entry.datetimeUpdated or existing.datetime_updated
                existing.bookorbit_pending_verification = true
                claims[existing] = entry
                stamp(existing)
            else
                local item = {
                    datetime = entry.datetime,
                    datetime_updated = entry.datetimeUpdated,
                    drawer = entry.drawer,
                    color = entry.color,
                    text = entry.text,
                    note = entry.note,
                    chapter = entry.chapter,
                    pageno = entry.pageno,
                    page = entry.pos0,
                    pos0 = entry.pos0,
                    pos1 = entry.pos1,
                    bookorbit_pending_verification = true,
                }
                table.insert(list, item)
                claims[item] = entry
                stamp(item)
            end
            touched = touched + 1
            table.insert(applied, ack(entry, {
                verified = false,
                pos0 = existing and existing.pos0 or entry.pos0,
                pos1 = existing and existing.pos1 or entry.pos1,
                pageno = existing and existing.pageno or entry.pageno,
            }))
        end
    end

    for _, entry in ipairs(to_apply.edit or {}) do
        local _, annotation = find(list, entry, claims)
        if not annotation then
            table.insert(applied, ack(entry, { failed = true }))
        else
            claims[annotation] = entry
            annotation.drawer = entry.drawer or annotation.drawer
            annotation.color = entry.color or annotation.color
            if entry.text and entry.text ~= "" then annotation.text = entry.text end
            annotation.note = entry.note
            if entry.chapter then annotation.chapter = entry.chapter end
            if entry.datetimeUpdated then annotation.datetime_updated = entry.datetimeUpdated end
            if type(annotation.pos0) == "string" then annotation.bookorbit_pending_verification = true end
            if entry.pos0 and entry.pos1 then
                annotation.page, annotation.pos0, annotation.pos1 = entry.pos0, entry.pos0, entry.pos1
            end
            touched = touched + 1
            stamp(annotation)
            table.insert(applied, ack(entry, {}))
        end
    end

    for _, entry in ipairs(to_apply.delete or {}) do
        local index = find(list, entry, claims)
        if index then
            table.remove(list, index)
            touched = touched + 1
        end
        -- Not here means already deleted; ack either way, like the official plugin.
        table.insert(deleted, { serverId = entry.serverId, status = "applied" })
    end
    return applied, deleted, stamps, touched
end

return Annotations
