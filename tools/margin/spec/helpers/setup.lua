-- busted helper for the Margin specs: module paths only, no KOReader runtime.
-- Run from the repository root (see tools/margin/run-tests.sh).
package.path = table.concat({
    "frontend/?.lua",
    "base/?.lua",
    "tools/margin/spec/?.lua",
    package.path,
}, ";")
