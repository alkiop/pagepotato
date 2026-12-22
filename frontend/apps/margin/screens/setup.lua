local kit = require("apps/margin/kit")
return kit.Screen:extend{ title = "setup", build = function() return kit.text("setup", "title") end }
