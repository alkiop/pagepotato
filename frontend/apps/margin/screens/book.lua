local kit = require("apps/margin/kit")
return kit.Screen:extend{ title = "book", build = function() return kit.text("book", "title") end }
