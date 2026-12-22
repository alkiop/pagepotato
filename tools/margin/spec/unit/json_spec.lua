-- luacheck: std +busted
local Json = require("apps/margin/bookorbit/json")

describe("JSON codec", function()
    it("forgets that an empty table was an array, so names can be put in it", function()
        local json = Json.new({ encode = tostring, decode = function()
            return { setup = setmetatable({}, { __jsontype = "array" }) }
        end })
        assert.is_nil(getmetatable(json:decode("x").setup))
    end)
end)
