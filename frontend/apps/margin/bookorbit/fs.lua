--[[--
Small filesystem facade for the BookOrbit service.

Uses Lua's io/os plus an optional lfs module for directories. Injected so specs
can point it at a temporary directory; nothing here knows about KOReader.
]]

local bit = require("bit")

local Fs = {}
Fs.__index = Fs

--- opts.lfs: an lfs-compatible module (KOReader: libs/libkoreader-lfs). Optional, but list() needs it.
function Fs.new(opts)
    opts = opts or {}
    return setmetatable({ lfs = opts.lfs }, Fs)
end

function Fs:open(path, mode)
    return io.open(path, mode)
end

function Fs:exists(path)
    local handle = io.open(path, "rb")
    if handle then handle:close() return true end
    return false
end

function Fs:size(path)
    local handle = io.open(path, "rb")
    if not handle then return nil end
    local size = handle:seek("end")
    handle:close()
    return size
end

function Fs:read(path)
    local handle = io.open(path, "rb")
    if not handle then return nil end
    local data = handle:read("*a")
    handle:close()
    return data
end

function Fs:remove(path)
    return os.remove(path)
end

function Fs:rename(from, to)
    return os.rename(from, to)
end

--- The names in a folder, newest first; empty when it can't be read.
function Fs:list(dir)
    local names, changed = {}, {}
    local ok, iterate, state = pcall(self.lfs.dir, dir)
    if not ok then return names end
    for name in iterate, state do
        table.insert(names, name)
        changed[name] = self.lfs.attributes(dir .. "/" .. name, "modification") or 0
    end
    table.sort(names, function(a, b)
        if changed[a] ~= changed[b] then return changed[a] > changed[b] end
        return a < b
    end)
    return names
end

function Fs:dirname(path)
    return path:match("^(.*)/[^/]*$")
end

function Fs:mkdirp(dir)
    if not dir or dir == "" then return true end
    if self.lfs then
        if self.lfs.attributes(dir, "mode") == "directory" then return true end
        local parent = self:dirname(dir)
        if parent and parent ~= dir then self:mkdirp(parent) end
        local ok, err = self.lfs.mkdir(dir)
        if ok or self.lfs.attributes(dir, "mode") == "directory" then return true end
        return nil, err
    end
    local ok = os.execute("mkdir -p '" .. dir:gsub("'", "'\\''") .. "'")
    return ok == true or ok == 0
end

--- Writes atomically: a temporary file next to the target, flushed, then renamed.
function Fs:writeAtomic(path, data)
    self:mkdirp(self:dirname(path))
    local temp = path .. ".tmp"
    local handle, err = io.open(temp, "wb")
    if not handle then return nil, err end
    local ok, write_err = handle:write(data)
    if not ok then
        handle:close()
        os.remove(temp)
        return nil, write_err
    end
    handle:flush()
    handle:close()
    local renamed, rename_err = os.rename(temp, path)
    if not renamed then
        os.remove(temp)
        return nil, rename_err
    end
    return true
end

--- KOReader's partial MD5 (util.partialMD5): MD5 over 1 KiB samples at
-- offsets 1024 << (2*i) for i = -1..10. This is the identity BookOrbit uses for
-- book files. `md5` must be a streaming MD5 like ffi/sha2's: md5() returns an
-- updater, updater(chunk) feeds it, updater() returns the hex digest.
function Fs:partialMD5(path, md5)
    local handle = io.open(path, "rb")
    if not handle then return nil end
    local update = md5()
    for i = -1, 10 do
        handle:seek("set", bit.lshift(1024, 2 * i))
        local sample = handle:read(1024)
        if sample then
            update(sample)
        else
            break
        end
    end
    handle:close()
    return update()
end

return Fs
