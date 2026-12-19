#!/usr/bin/env bash
# Runs Margin's BookOrbit service specs under LuaJIT + busted.
#   tools/margin/run-tests.sh            unit specs
#   tools/margin/run-tests.sh integration  mock-server integration specs
#   tools/margin/run-tests.sh all
# Needs: luajit, busted, lua-cjson, lua-socket (apt: luajit lua-busted lua-cjson lua-socket),
# python3 for the mock server, and the base submodule (for ffi/sha2.lua).
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/../.."

BUSTED="$(command -v busted)"
suite="${1:-unit}"
case "${suite}" in
    unit) dirs=(tools/margin/spec/unit) ;;
    integration) dirs=(tools/margin/spec/integration) ;;
    all) dirs=(tools/margin/spec/unit tools/margin/spec/integration) ;;
    *)
        echo "usage: $0 [unit|integration|all]" >&2
        exit 2
        ;;
esac

exec luajit "${BUSTED}" --helper=tools/margin/spec/helpers/setup.lua --pattern=_spec "${dirs[@]}"
