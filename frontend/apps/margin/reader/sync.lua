--[[--
The reader's half of sync: what this device knows about its books (for the
service's sweep), the check when a book opens, and the push when it closes.

Opening and closing first ask the server something small in a child process, so
an unreachable server never freezes a page. Everything a failed push leaves
behind is still in the sidecar and the statistics database, where the next sweep
finds it.
]]

local DocSettings = require("docsettings")
local UIManager = require("ui/uimanager")
local ffiUtil = require("ffi/util")

local Sync = {}

--- Runs task() in a child process and calls done(result) here, nil when it failed.
local function inBackground(task, done)
    local buffer = require("string.buffer")
    local pid, fd = ffiUtil.runInSubProcess(function(_, write_fd)
        local ok, result = pcall(task)
        ffiUtil.writeToFD(write_fd, buffer.encode(ok and result or false), true)
    end, true)
    if not pid then return done(nil) end
    local function poll()
        if ffiUtil.getNonBlockingReadSize(fd) == 0 and not ffiUtil.isSubProcessDone(pid) then
            return UIManager:scheduleIn(0.2, poll)
        end
        local raw = ffiUtil.readAllFromFD(fd)
        ffiUtil.isSubProcessDone(pid, true)
        local ok, result = pcall(buffer.decode, raw)
        done(ok and result or nil)
    end
    UIManager:scheduleIn(0.1, poll)
end

--- Where the server thinks the reader is, and whether highlights are waiting.
-- done({ remote, pending }) or done(nil) when the server can't be reached.
local function ask(service, hash, done)
    if not service.ctx.network.isOnline() then return done(nil) end
    -- The key store lives on the Android side, which a child process can't call.
    local credentials = service.config:credentials()
    inBackground(function()
        service.config.credentials = function() return credentials end
        local remote = service.progress:fetch(hash)
        if not remote then return false end
        local pending = service.annotations:pending({ hash })
        return { remote = remote, pending = not pending or pending[hash] == true }
    end, done)
end

---------------------------------------------------------------------------
-- What this device knows
---------------------------------------------------------------------------

--- Rows of the statistics plugin's database for one book, oldest first.
local function readEvents(hash)
    return function(watermark, limit)
        local SQ3 = require("lua-ljsqlite3/init")
        local conn = SQ3.open(require("datastorage"):getSettingsDir() .. "/statistics.sqlite3")
        local stmt = conn:prepare([[
            SELECT page, start_time, duration, total_pages FROM page_stat_data
            WHERE id_book IN (SELECT id FROM book WHERE md5 = ?) AND start_time > ?
            ORDER BY start_time, page LIMIT ?;]])
        local rows, out = stmt:reset():bind(hash, watermark, limit):resultset("i"), {}
        for i = 1, rows and #rows[1] or 0 do
            out[i] = {
                page = tonumber(rows[1][i]), startTime = tonumber(rows[2][i]),
                durationSeconds = tonumber(rows[3][i]), totalPages = tonumber(rows[4][i]),
            }
        end
        stmt:close()
        conn:close()
        return out
    end
end

local function anyPending(list)
    for _, item in ipairs(list) do
        if item.bookorbit_pending_verification then return true end
    end
    return false
end

--- One book as sync.lua wants it. `settings` are its sidecar's; `list` its highlights.
local function snapshot(service, hash, settings, list, apply)
    local read_at = settings:readSetting("margin_read_at")
    local exchanged = service.sync:bookState(hash).annExchangedAt
    return {
        hash = hash, annotations = list, apply = apply,
        summary = settings:readSetting("summary"),
        read_events = readEvents(hash),
        -- A highlight still waiting for its check is left out of the list we send,
        -- so the list must not count as complete or the server would delete it.
        keys_complete = not anyPending(list),
        -- "new" tells the server that a missing highlight was never here.
        sidecar_state = exchanged and exchanged >= (settings:readSetting("margin_since") or math.huge) and "known" or "new",
        progress = read_at and {
            percentage = settings:readSetting("percent_finished"), timestamp = read_at,
            progress = settings:readSetting("last_xpointer") or tostring(settings:readSetting("last_page") or 1),
        } or nil,
    }
end

--- The service's local_books provider. Never asked while a book is open.
function Sync.provider(service)
    return {
        list = function()
            local out = {}
            for _, file in ipairs(service.delivery:entries()) do
                if file.hash then table.insert(out, { hash = file.hash }) end
            end
            return out
        end,
        snapshot = function(hash)
            local file = service.delivery:byHash(hash)
            if not file or not DocSettings:hasSidecarFile(file.path) then return {} end
            local settings = DocSettings:open(file.path)
            local list = settings:readSetting("annotations") or {}
            return snapshot(service, hash, settings, list, function(to_apply)
                local applied, deleted, stamps = service.annotations:applyToList(list, to_apply)
                settings:saveSetting("annotations", list)
                settings:makeTrue("annotations_externally_modified") -- sorted when next opened
                settings:flush()
                return applied, deleted, stamps
            end)
        end,
    }
end

---------------------------------------------------------------------------
-- The open book
---------------------------------------------------------------------------

local function squash(text) return (tostring(text or ""):gsub("[%s\u{00AD}]+", "")) end

--- Confirms highlights the server placed: the book must have their text at that spot.
-- The others (another edition) stay as they came, unconfirmed.
function Sync.verify(ui)
    if not ui.rolling then return end
    local list, doc = ui.annotation.annotations, ui.document
    if not anyPending(list) then return end
    for _, item in ipairs(list) do
        if item.bookorbit_pending_verification then
            item.page = item.pos0
            local here = doc:isXPointerInDocument(item.pos0) and doc:isXPointerInDocument(item.pos1)
                and doc:getTextFromXPointers(item.pos0, item.pos1)
            if here and (squash(item.text) == "" or squash(here) == squash(item.text)) then
                item.bookorbit_pending_verification = nil
                item.color = item.color or ui.view.highlight.saved_color
                item.chapter = item.chapter or ui.highlight:getHighlightChapter(item.pos0)
            end
        end
    end
    ui.annotation:updateAnnotations(true, true)
    ui.view:resetHighlightBoxesCache()
    UIManager:setDirty(ui.dialog, "ui")
end

local function openSnapshot(service, ui, hash)
    ui:saveSettings()
    return snapshot(service, hash, ui.doc_settings, ui.annotation.annotations, function(to_apply)
        local applied, deleted, stamps = service.annotations:applyToList(ui.annotation.annotations, to_apply)
        Sync.verify(ui)
        return applied, deleted, stamps
    end)
end

--- Asks the server once the page is up. jump(decision) is called when the reader was
-- last somewhere else; decision.first when this device never had the book open.
-- Otherwise settled(reached), when given.
function Sync.onOpen(service, ui, hash, jump, settled)
    ask(service, hash, function(answer)
        if not ui.document then return end
        if not answer then return settled and settled(false) end
        local progress = service.progress
        local remote = answer.remote
        local conflict = progress:conflicts()[hash]
        if conflict then
            progress:clearConflict(hash)
            service.store:save()
        end
        local read_at = ui.doc_settings:readSetting("margin_read_at")
        local decision = progress:compare(remote, {
            percentage = ui.potato:percent(), progress = ui.potato:position(),
            last_change = read_at or 0, page_count = ui.document:getPageCount(),
            compared_since_open = ui.potato.compared,
        })
        ui.potato.compared = true
        if answer.pending then
            local snap = openSnapshot(service, ui, hash)
            service.annotations:exchange(snap)
            service.store:save()
        end
        if decision.action == "prompt" and (decision.newer or conflict) then
            decision.first = read_at == nil
            jump(decision)
        elseif settled then
            settled(true)
        end
    end)
end

--- The book went to its sidecar; sends what changed. done() when there is news for Home.
function Sync.onClosed(service, hash, done)
    ask(service, hash, function(answer)
        local snap = service.ctx.local_books.snapshot(hash)
        if not snap.hash then return end
        local position = snap.progress or {}
        if not answer then
            if position.percentage then
                service.outbox:enqueue("progress", "progress:" .. hash, {
                    hash = hash, percentage = position.percentage, progress = position.progress, timestamp = position.timestamp,
                })
            end
            return done()
        end
        local remote = answer.remote
        local theirs = remote.has_remote and remote.device_id ~= service.config:device().id
            and (remote.timestamp or 0) > (position.timestamp or 0)
        if not theirs then
            snap.percentage, snap.progress, snap.timestamp = position.percentage, position.progress, position.timestamp
        end
        service.sync:onBookClose(snap)
        done()
    end)
end

--- Sends the open book's position, and with `all` its highlights too. Going to sleep
-- there is only time for the position; the rest waits.
function Sync.push(service, ui, hash, all)
    local snap = openSnapshot(service, ui, hash)
    if all then
        service.annotations:exchange(snap)
        service.store:save()
    end
    local position = snap.progress
    if position and position.percentage and position.timestamp > (service.sync:bookState(hash).progressPushedAt or 0) then
        service.progress:pushOrQueue(hash, position.percentage, position.progress, position.timestamp)
        service.store:save()
    end
end

return Sync
