--[[-- Design tokens. docs/design.md explains them; screens must not invent their own. ]]

local Blitbuffer = require("ffi/blitbuffer")
local Font = require("ui/font")
local Screen = require("device").screen

local DIR = "./frontend/apps/margin/"
local SLAB, SLAB_BOLD = DIR .. "fonts/Bitter-Regular.ttf", DIR .. "fonts/Bitter-Bold.ttf"
local SERIF, SERIF_BOLD = DIR .. "fonts/Literata-Regular.ttf", DIR .. "fonts/Literata-Bold.ttf"

Font.bold_font_variant[SLAB] = SLAB_BOLD
Font.regular_font_variant[SLAB_BOLD] = SLAB
Font.bold_font_variant[SERIF] = SERIF_BOLD
Font.regular_font_variant[SERIF_BOLD] = SERIF

-- KOReader's own dialogs and keyboard follow along.
for name, file in pairs(Font.fontmap) do
    if file == "NotoSans-Regular.ttf" then Font.fontmap[name] = SLAB
    elseif file == "NotoSans-Bold.ttf" then Font.fontmap[name] = SLAB_BOLD end
end
Font.fontmap.infont = SLAB

local function u(n) return Screen:scaleBySize(n) end

return {
    u = u,
    dir = DIR,
    black = Blitbuffer.COLOR_BLACK,
    white = Blitbuffer.COLOR_WHITE,
    secondary = Blitbuffer.Color8(0x55),
    border = Blitbuffer.Color8(0xAA),
    rule = Blitbuffer.Color8(0xBB),
    -- Each stays legible when the panel turns it to gray.
    blue = Blitbuffer.ColorRGB32(0x2C, 0x52, 0x82, 0xFF),
    blue_tint = Blitbuffer.ColorRGB32(0xD3, 0xE0, 0xEE, 0xFF),
    green = Blitbuffer.ColorRGB32(0x2B, 0x63, 0x48, 0xFF),
    maroon = Blitbuffer.ColorRGB32(0x7D, 0x2B, 0x3B, 0xFF),
    maroon_tint = Blitbuffer.ColorRGB32(0xEC, 0xD9, 0xDC, 0xFF),
    brown = Blitbuffer.ColorRGB32(0x94, 0x76, 0x66, 0xFF),
    margin = u(32),
    top = u(30), -- the same air above a page as beside it, once the title's own leading is counted
    hairline = math.max(1, u(0.5)),
    touch = u(44),
    gap = { xs = u(4), s = u(8), m = u(16), l = u(28), xl = u(48) },
    style = {
        display = { SLAB_BOLD, 38 }, -- the one line of a first-run page
        title = { SLAB_BOLD, 28 },
        book_l = { SLAB_BOLD, 22 },
        book_m = { SLAB_BOLD, 18 },
        prose = { SERIF, 17 },
        body = { SLAB, 18 },
        strong = { SLAB_BOLD, 18 },
        small = { SLAB, 15 },
        small_strong = { SLAB_BOLD, 15 },
        toolbar = { SLAB, 21 }, -- "Aa", as tall as the icons beside it
        caption = { SLAB_BOLD, 13 },
    },
}
