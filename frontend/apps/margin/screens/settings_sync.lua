local app = require("apps/margin/app")
local kit = require("apps/margin/kit")

local Sync = kit.Screen:extend{ title = "Sync", live = true }

local KINDS = { progress = "Reading position", request = "Book request", read_status = "Finished mark" }

--- What waits to be sent or fetched: { label, value } rows.
function Sync:queue()
    local service = app.service
    local rows = {}
    for _, entry in ipairs((service.outbox:entries())) do
        local payload = entry.payload or {}
        local id = payload.book_id or service.sync:bookState(payload.hash or "").bookId
        local book = id and app.books:get(id)
        table.insert(rows, { payload.title or book and book.title or KINDS[entry.kind] or "Change",
            entry.blocked and "Not accepted" or KINDS[entry.kind] or "" })
    end
    for _, title in pairs(service.store:ns("waiting")) do table.insert(rows, { title, "Waiting for Wi-Fi" }) end
    return rows
end

function Sync:build(width, height)
    local service = app.service
    local settings = service.store:ns("settings")
    local content = kit.col{
        kit.item(width, "Last sync", app.syncing and "Syncing" or kit.ago(service.store:ns("sync").last_sync_at)),
        kit.item(width, "Large downloads on metered networks", settings.large_on_metered and "On" or "Off", function()
            settings.large_on_metered = not settings.large_on_metered
            service.store:save()
            self:update()
        end),
        kit.note(width, "Reading positions, highlights and requests always sync. Books over 10 MB wait for Wi-Fi unless this is on."),
        kit.button("Sync now", function() app:sync("manual") end),
        kit.v("l"),
    }
    if app.sync_error then
        table.insert(content, kit.para(app.explain(app.sync_error), "body", width))
        table.insert(content, kit.v("l"))
    end
    local queue = self:queue()
    table.insert(content, kit.text(#queue > 0 and "Waiting to sync" or "Everything on this device is synced.",
        #queue > 0 and "strong" or "body"))
    table.insert(content, kit.v("s"))
    table.insert(content, kit.list(self, width, height - content:getSize().h, queue,
        function(row) return kit.item(width, row[1], row[2]) end))
    return content
end

return Sync
