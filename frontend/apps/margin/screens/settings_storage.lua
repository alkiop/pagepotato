local app = require("apps/margin/app")
local kit = require("apps/margin/kit")
local theme = require("apps/margin/theme")
local util = require("util")

local Storage = kit.Screen:extend{ title = "Storage" }

--- Downloaded books, largest first.
local function downloads()
    local list, total, finished = {}, 0, {}
    for _, file in ipairs(app.service.delivery:entries()) do
        local size = app.service.ctx.fs:size(file.path)
        if size then
            local book = app.books:get(file.book_id)
            local entry = { file = file, size = size, title = book and book.title or util.splitFileNameSuffix(file.path:match("[^/]*$")) }
            total = total + size
            table.insert(list, entry)
            if book and book.finished then table.insert(finished, entry) end
        end
    end
    table.sort(list, function(a, b) return a.size > b.size end)
    return list, total, finished
end

local function booksLine(list, total)
    if #list == 0 then return "No books" end
    return #list .. (#list == 1 and " book, " or " books, ") .. util.getFriendlySize(total)
end

--- "12 books, 48 MB", for the settings list.
function Storage.used() return booksLine(downloads()) end

function Storage:remove(entries, question)
    kit.ask(question .. " You can download again from your library.", {
        { "Cancel" }, { "Remove", function()
            local failed
            for _, entry in ipairs(entries) do
                failed = not app.service.delivery:removeDownload(entry.file.file_id) or failed
            end
            self:update()
            if failed then kit.ask("Some books couldn't be removed. Restart the device, then try again.", { { "OK" } }) end
        end },
    })
end

function Storage:build(width, height)
    local list, total, finished = downloads()
    local disk = util.diskUsage(app.service.ctx.download_dir)
    local content = kit.col{
        kit.item(width, "Free space", disk.available
            and util.getFriendlySize(disk.available) .. " of " .. util.getFriendlySize(disk.total) or "Unknown"),
        kit.item(width, "Books on this device", booksLine(list, total)),
    }
    if #finished > 0 then
        table.insert(content, kit.item(width, "Remove finished books", #finished == 1 and "1 book" or #finished .. " books", function()
            self:remove(finished, #finished == 1 and "Remove 1 finished book from this device?"
                or "Remove " .. #finished .. " finished books from this device?")
        end))
    end
    if #list == 0 then return content end
    table.insert(content, kit.v("l"))
    table.insert(content, kit.spread(width, kit.text("Downloaded", "strong"),
        kit.text("Tap a book to remove it", "small", { color = theme.secondary })))
    table.insert(content, kit.v("s"))
    return kit.col{ content, kit.list(self, width, height - content:getSize().h, list, function(entry)
        return kit.item(width, kit.text(entry.title, "book_m", { width = math.floor(width * 0.75) }),
            kit.text(util.getFriendlySize(entry.size), "small", { color = theme.secondary }),
            function() self:remove({ entry }, "Remove “" .. entry.title .. "” from this device?") end)
    end) }
end

return Storage
