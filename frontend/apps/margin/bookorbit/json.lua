--[[--
JSON codec wrapper.

The service never requires a JSON library itself. The caller injects one:
KOReader's rapidjson on the device, lua-cjson's decoder plus a small Lua
encoder under plain busted. This wrapper gives both the same behaviour:

- empty Lua tables encode as `[]` (every empty table we send is an array; the
  server's validators reject `{}` where an array is expected);
- JSON null decodes to nil, so it never leaks into truthiness checks;
- `Json.null` (the codec's own sentinel) encodes a literal null, for fields
  such as `{ rating = null }` that clear a value.
]]

local Json = {}
Json.__index = Json

local function scrub(value, null)
    if value == null then return nil end
    if type(value) == "table" then
        -- rapidjson marks [] as an array for good: names put in it later would be saved as [] again.
        if next(value) == nil then setmetatable(value, nil) end
        for key, item in pairs(value) do
            value[key] = scrub(item, null)
        end
    end
    return value
end

--- opts: encode(value) -> string, decode(string) -> value, null = sentinel.
function Json.new(opts)
    assert(type(opts.encode) == "function" and type(opts.decode) == "function", "json codec needs encode and decode")
    return setmetatable({ _encode = opts.encode, _decode = opts.decode, null = opts.null }, Json)
end

function Json:encode(value)
    local ok, encoded = pcall(self._encode, value)
    if not ok or type(encoded) ~= "string" then return nil, tostring(encoded) end
    return encoded
end

function Json:decode(text)
    if text == nil or text == "" then return nil, "empty" end
    local ok, decoded = pcall(self._decode, text)
    if not ok then return nil, tostring(decoded) end
    return scrub(decoded, self.null)
end

--- Codec backed by KOReader's rapidjson.
function Json.rapidjson()
    local rapidjson = require("rapidjson")
    return Json.new({
        encode = function(value) return rapidjson.encode(value, { empty_table_as_array = true }) end,
        decode = function(text) return rapidjson.decode(text) end,
        null = rapidjson.null,
    })
end

local ESCAPES = {
    ['"'] = '\\"', ["\\"] = "\\\\", ["\b"] = "\\b", ["\f"] = "\\f",
    ["\n"] = "\\n", ["\r"] = "\\r", ["\t"] = "\\t",
}

local function encodeString(text)
    return '"' .. text:gsub('[%c"\\]', function(char)
        return ESCAPES[char] or string.format("\\u%04x", char:byte())
    end) .. '"'
end

--- Small pure-Lua encoder with the rules above (arrays are tables whose keys
-- are exactly 1..n; empty tables are arrays). Used with lua-cjson's decoder in
-- the specs, because older lua-cjson cannot encode empty tables as arrays.
function Json.luaEncoder(null)
    local function encode(value, depth)
        depth = depth or 0
        assert(depth < 64, "json: nesting too deep")
        local kind = type(value)
        if value == nil or value == null then return "null" end
        if kind == "boolean" then return value and "true" or "false" end
        if kind == "number" then
            assert(value == value and value ~= math.huge and value ~= -math.huge, "json: invalid number")
            if value % 1 == 0 and math.abs(value) < 2^53 then return string.format("%d", value) end
            return string.format("%.14g", value)
        end
        if kind == "string" then return encodeString(value) end
        assert(kind == "table", "json: cannot encode " .. kind)
        local count, max = 0, 0
        for key in pairs(value) do
            count = count + 1
            if max >= 0 and type(key) == "number" and key > 0 and key % 1 == 0 then
                if key > max then max = key end
            else
                max = -1
            end
        end
        local parts = {}
        if max >= 0 and max == count then
            for index = 1, count do parts[index] = encode(value[index], depth + 1) end
            return "[" .. table.concat(parts, ",") .. "]"
        end
        local keys = {}
        for key in pairs(value) do
            assert(type(key) == "string", "json: object keys must be strings")
            table.insert(keys, key)
        end
        table.sort(keys)
        for _, key in ipairs(keys) do
            table.insert(parts, encodeString(key) .. ":" .. encode(value[key], depth + 1))
        end
        return "{" .. table.concat(parts, ",") .. "}"
    end
    return encode
end

--- Codec backed by lua-cjson's decoder (used by the specs).
function Json.cjson()
    local cjson = require("cjson")
    return Json.new({
        encode = Json.luaEncoder(cjson.null),
        decode = function(text) return cjson.decode(text) end,
        null = cjson.null,
    })
end

return Json
