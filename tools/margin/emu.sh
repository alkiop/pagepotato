#!/usr/bin/env bash
# Run this checkout's Lua on a prebuilt KOReader Linux release, headless, and drive it.
#   emu.sh start [reader.lua args]   emu.sh tap X Y   emu.sh hold X Y   emu.sh swipe X1 Y1 X2 Y2
#   emu.sh type TEXT                 emu.sh key NAME  emu.sh shot out.png   emu.sh log   emu.sh stop
# EMU_DIR holds the runtime and one instance's data; EMU_DISPLAY its X display. Give each parallel instance its own.
# Needs: Xvfb xdotool imagemagick curl.
set -euo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
RELEASE="${EMU_RELEASE:-v2026.07.1}"
EMU_DIR="${EMU_DIR:?set EMU_DIR to a scratch directory}"
export DISPLAY=":${EMU_DISPLAY:-9}"
run="${EMU_DIR}/run"

setup() {
    [[ -e "${run}/.ready" ]] && return
    mkdir -p "${run}" "${EMU_DIR}/home"
    local tar="${EMU_TARBALL:-${EMU_DIR}/koreader.tar.xz}"
    [[ -e "${tar}" ]] || curl -fsSL -o "${tar}" "https://github.com/koreader/koreader/releases/download/${RELEASE}/koreader-linux-x86_64-${RELEASE}.tar.xz"
    tar -xf "${tar}" -C "${run}" --strip-components=2 \
        --exclude='lib/koreader/frontend' --exclude='lib/koreader/plugins' --exclude='lib/koreader/resources' \
        --exclude='lib/koreader/reader.lua' --exclude='lib/koreader/datastorage.lua' \
        --exclude='lib/koreader/defaults.lua' --exclude='lib/koreader/setupkoenv.lua' lib/koreader
    for f in frontend plugins resources reader.lua datastorage.lua defaults.lua setupkoenv.lua; do
        ln -sfn "${REPO}/${f}" "${run}/${f}"
    done
    touch "${run}/.ready"
}

case "${1:-}" in
    start)
        shift
        setup
        if ! xdotool getdisplaygeometry >/dev/null 2>&1; then
            Xvfb "${DISPLAY}" -screen 0 1264x1680x24 >/dev/null 2>&1 &
            sleep 1
        fi
        cd "${run}"
        export KO_HOME="${EMU_DIR}/home" EMULATE_READER_W=1264 EMULATE_READER_H=1680 EMULATE_READER_DPI=300
        nohup ./luajit reader.lua "$@" >"${EMU_DIR}/log" 2>&1 &
        echo $! >"${EMU_DIR}/pid"
        sleep "${EMU_WAIT:-4}"
        ;;
    tap) xdotool mousemove "$2" "$3" mousedown 1 sleep 0.08 mouseup 1 sleep 1 ;;
    hold) xdotool mousemove "$2" "$3" mousedown 1 sleep 0.9 mouseup 1 sleep 1 ;;
    swipe) xdotool mousemove "$2" "$3" mousedown 1 sleep 0.05 mousemove "$4" "$5" sleep 0.05 mouseup 1 sleep 1 ;;
    type) xdotool type --delay 60 "$2" ;;
    key) xdotool key "$2" sleep 1 ;;
    shot) import -window root "$2" ;;
    log) cat "${EMU_DIR}/log" ;;
    stop) kill "$(cat "${EMU_DIR}/pid")" ;;
    *) sed -n '2,7p' "${BASH_SOURCE[0]}"; exit 1 ;;
esac
