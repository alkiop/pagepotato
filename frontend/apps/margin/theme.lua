--[[-- Design tokens. docs/design.md explains them; screens must not invent their own. ]]

local Blitbuffer = require("ffi/blitbuffer")
local Font = require("ui/font")
local Screen = require("device").screen

local DIR = "./frontend/apps/margin/"
local SANS, SANS_BOLD = DIR .. "fonts/SourceSans3-Regular.ttf", DIR .. "fonts/SourceSans3-Semibold.ttf"
local SERIF, SERIF_BOLD = DIR .. "fonts/Literata-Regular.ttf", DIR .. "fonts/Literata-Bold.ttf"

Font.bold_font_variant[SANS] = SANS_BOLD
Font.regular_font_variant[SANS_BOLD] = SANS
Font.bold_font_variant[SERIF] = SERIF_BOLD
Font.regular_font_variant[SERIF_BOLD] = SERIF

-- KOReader's own dialogs and keyboard follow along.
for name, file in pairs(Font.fontmap) do
    if file == "NotoSans-Regular.ttf" then Font.fontmap[name] = SANS
    elseif file == "NotoSans-Bold.ttf" then Font.fontmap[name] = SANS_BOLD end
end
Font.fontmap.infont = SANS

local function u(n) return Screen:scaleBySize(n) end

return {
    u = u,
    dir = DIR,
    black = Blitbuffer.COLOR_BLACK,
    white = Blitbuffer.COLOR_WHITE,
    secondary = Blitbuffer.Color8(0x55),
    border = Blitbuffer.Color8(0xAA),
    rule = Blitbuffer.Color8(0xDD),
    margin = u(34),
    hairline = math.max(1, u(0.5)),
    touch = u(44),
    gap = { xs = u(4), s = u(8), m = u(16), l = u(28), xl = u(48) },
    style = {
        title = { SERIF, 28 },
        book_l = { SERIF_BOLD, 25 },
        book_m = { SERIF, 19 },
        prose = { SERIF, 17 },
        body = { SANS, 19 },
        strong = { SANS_BOLD, 19 },
        small = { SANS, 16 },
    },
}
