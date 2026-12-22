--[[-- What lies over the page: a bar at the top edge, a sheet at the bottom one, or
both, with the page showing between them. A tap on the page puts it away.

    Layer.show(ui, { top = function(width) .. end, bottom = .., on_close = .. })
]]

local BottomContainer = require("ui/widget/container/bottomcontainer")
local Device = require("device")
local Event = require("ui/event")
local FrameContainer = require("ui/widget/container/framecontainer")
local Geom = require("ui/geometry")
local GestureRange = require("ui/gesturerange")
local InputContainer = require("ui/widget/container/inputcontainer")
local OverlapGroup = require("ui/widget/overlapgroup")
local UIManager = require("ui/uimanager")
local kit = require("apps/margin/kit")
local theme = require("apps/margin/theme")
local Input = Device.input
local Screen = Device.screen

local Layer = InputContainer:extend{}

function Layer:init()
    self.dimen = Geom:new{ x = 0, y = 0, w = Screen:getWidth(), h = Screen:getHeight() }
    self.ges_events.TapOut = { GestureRange:new{ ges = "tap", range = self.dimen } }
    if Device:hasKeys() then
        self.key_events.Close = { { Input.group.Back } }
        self.key_events.PressMenu = { { "Menu" } }
        self.key_events.TurnForward = { { Input.group.PgFwd } }
        self.key_events.TurnBack = { { Input.group.PgBack } }
    end
    self:layout()
end

function Layer:layout()
    local width = self.dimen.w
    local edge = kit.rule(width, theme.black, theme.u(1))
    local function frame(content, at_top)
        local inner = kit.row{ kit.h(theme.margin), content, kit.h(theme.margin) }
        return FrameContainer:new{
            background = theme.white, bordersize = 0, padding = 0, margin = 0,
            at_top and kit.col{ inner, edge } or kit.col{ edge, kit.v("l"), inner, kit.v("l") },
        }
    end
    local inner_w = width - 2 * theme.margin
    if self[1] then self[1]:free() end
    self.head = self.top and frame(self.top(inner_w, self), true)
    self.foot = self.bottom and frame(self.bottom(inner_w, self))
    self[1] = OverlapGroup:new{
        dimen = self.dimen:copy(),
        self.head or kit.v(0),
        self.foot and BottomContainer:new{ dimen = self.dimen:copy(), self.foot } or kit.v(0),
    }
end

--- Refreshes the bars and nothing between them. `before`: what they covered last.
function Layer:refresh(before)
    for _, part in ipairs({ "head", "foot" }) do
        local old = before and before[part]
        if self[part] or old then
            UIManager:setDirty(self, function()
                local now = self[part] and self[part].dimen
                return "ui", old and now and old:combine(now) or now or old
            end)
        end
    end
end

function Layer:covered()
    return { head = self.head and self.head.dimen, foot = self.foot and self.foot.dimen }
end

function Layer:update()
    local before = self:covered()
    self:layout()
    -- The page has to come back where a taller sheet was.
    UIManager:setDirty(self.ui.dialog, "ui", before.foot or before.head)
    self:refresh(before)
end

function Layer:onShow() self:refresh(); return true end

function Layer:onTapOut(_, ges)
    if (not self.head or ges.pos:notIntersectWith(self.head.dimen))
            and (not self.foot or ges.pos:notIntersectWith(self.foot.dimen)) then
        self:onClose()
    end
    return true
end

function Layer:onClose()
    if self.closed then return true end
    self.closed = true
    UIManager:close(self)
    for _, dimen in pairs(self:covered()) do UIManager:setDirty(self.ui.dialog, "ui", dimen) end
    if self.on_close then self.on_close() end
    return true
end

function Layer:onPressMenu() return self:onClose() end
function Layer:onTurnForward() self:onClose(); self.ui:handleEvent(Event:new("GotoViewRel", 1)); return true end
function Layer:onTurnBack() self:onClose(); self.ui:handleEvent(Event:new("GotoViewRel", -1)); return true end

function Layer.show(ui, opts)
    opts.ui = ui
    local layer = Layer:new(opts)
    UIManager:show(layer)
    return layer
end

return Layer
