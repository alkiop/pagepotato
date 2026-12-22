#!/usr/bin/env bash
# Boots the Potato APK on the connected emulator, checks that it stays up, and
# exercises apps/margin/system through the real Android bridge.
#   tools/margin/android-smoke.sh <apk> <output dir>
# Needs an AOSP (rootable) image: `adb root` is used to look for leaked secrets.
set -uo pipefail

APK="$1"
OUT="$2"
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PKG=xyz.thakore.potato
ACTIVITY="${PKG}/org.koreader.launcher.MainActivity"
DATA=/sdcard/potato
SECRET="bok_smoke_$$"
failures=0

mkdir -p "${OUT}"
: >"${OUT}/results.txt"

note() { echo "$*" | tee -a "${OUT}/results.txt"; }
check() { # name, expected (extended regex), actual
    if grep -qE "^($2)\$" <<<"$3"; then
        note "PASS $1: $3"
    else
        note "FAIL $1: got '$3', wanted '$2'"
        failures=$((failures + 1))
    fi
}
shot() { adb exec-out screencap -p >"${OUT}/$1.png"; }

# Evaluates a Lua expression inside the app (see android-probe.lua).
lua() {
    local i
    adb shell rm -f "${DATA}/probe.out"
    printf '%s' "$1" >"${OUT}/.probe"
    adb push "${OUT}/.probe" "${DATA}/probe.new" >/dev/null 2>&1
    adb shell mv "${DATA}/probe.new" "${DATA}/probe.lua"
    for i in $(seq 60); do
        if adb shell "[ -f ${DATA}/probe.out ]"; then
            adb shell cat "${DATA}/probe.out" | tr -d '\r'
            return
        fi
        sleep 0.5
    done
    echo "no answer"
}

# Waits until the Lua side answers.
wait_for_app() {
    local i
    for i in $(seq 10); do
        [[ "$(lua true)" == true ]] && return 0
    done
    return 1
}

focus() { adb shell dumpsys window | grep -m1 mCurrentFocus | tr -d '\r'; }

adb logcat -G 16M
adb logcat -c
adb logcat -v time >"${OUT}/logcat.txt" &
logcat_pid=$!

# The Boox Go Color 7's screen.
adb shell wm size 1264x1680
adb shell wm density 300
adb shell svc power stayon true

adb install "${APK}" || exit 1
adb shell mkdir -p "${DATA}/patches"
adb push "${HERE}/android-probe.lua" "${DATA}/patches/2-probe.lua"

for op in MANAGE_EXTERNAL_STORAGE WRITE_SETTINGS REQUEST_INSTALL_PACKAGES; do
    adb shell appops set "${PKG}" "${op}" allow
done

adb shell am start -W -n "${ACTIVITY}"
wait_for_app
check "app starts and runs Lua" 0 $?
sleep 5
shot 01-first-start
sleep 60 # Let the screens' own timers run.
check "alive after 60 s on the wizard" true "$(lua true)"
pid="$(adb shell pidof "${PKG}" | tr -d '\r')"
check "process alive" '[0-9]+' "${pid}"

check "is_android" true "$(lua 'system.is_android')"
check "version" '".+-margin\.[0-9]+"' "$(lua 'system.version()')"
check "default home before" false "$(lua 'system.isDefaultHome()')"
check "storage permission" true "$(lua 'system.permissions.has("storage")')"
check "write_settings permission" true "$(lua 'system.permissions.has("write_settings")')"
check "install permission" true "$(lua 'system.permissions.has("install")')"
check "location permission before" false "$(lua 'system.permissions.has("location")')"
check "metered" 'true|false' "$(lua 'system.isMetered()')"
check "scan without location permission" 'nil ".*location permission.*"' "$(lua 'system.wifi.startScan()')"

# System dialogs and screens: opened, photographed, left with Back.
check "request location" true "$(lua 'system.permissions.request("location")')"
sleep 3
note "INFO focus: $(focus)"
shot 02-request-location
adb shell input keyevent BACK
sleep 1
adb shell pm grant "${PKG}" android.permission.ACCESS_COARSE_LOCATION
adb shell pm grant "${PKG}" android.permission.ACCESS_FINE_LOCATION
check "location permission after" true "$(lua 'system.permissions.has("location")')"
adb shell cmd location set-location-enabled true
check "location on" true "$(lua 'system.locationEnabled()')"
sleep 60
check "alive 60 s after granting location" true "$(lua true)"
shot 02b-location-granted

check "set sleep timeout" 'true 7' "$(lua 'system.setScreenTimeout(7), system.getScreenTimeout()')"
adb shell settings put system screen_off_timeout 1800000

# Secrets.
check "secret missing" nil "$(lua 'system.secrets.get("api_key")')"
check "secret round trip" "true \"${SECRET}\"" \
    "$(lua "system.secretStore():set('api_key', '${SECRET}'), system.secretStore():get('api_key')")"
check "secret with emoji" 'true true' \
    "$(lua 'system.secrets.set("ko_user", "Zoë 🥔 & co"), system.secrets.get("ko_user") == "Zoë 🥔 & co"')"
check "secret delete" 'true nil' "$(lua 'system.secrets.delete("ko_user"), system.secrets.get("ko_user")')"

# Wi-Fi, Plan A. The emulator offers one open access point, AndroidWifi.
check "wifi on at start" true "$(lua 'system.wifi.isEnabled()')"
check "wifi scan" true "$(lua 'system.wifi.startScan()')"
sleep 8
scan="$(lua 'system.wifi.scanResults()')"
check "wifi scan results" '.*"AndroidWifi".*' "${scan}"
check "wifi current" '\{"ssid":"AndroidWifi"\}' "$(lua 'system.wifi.current()')"
check "wifi off" true "$(lua 'system.wifi.setEnabled(false)')"
sleep 4
check "wifi is off" 'false nil' "$(lua 'system.wifi.isEnabled(), (system.wifi.current())')"
check "scan while off" 'nil "Wi-Fi is off."' "$(lua 'system.wifi.startScan()')"
check "wifi on" true "$(lua 'system.wifi.setEnabled(true)')"
sleep 15
check "wifi is on" true "$(lua 'system.wifi.isEnabled()')"
note "INFO after toggling: $(lua 'system.wifi.current()')"
check "forget a network Potato did not add" 'nil "Android only lets Potato forget.*"' "$(lua 'system.wifi.forget("AndroidWifi")')"
check "connect" true "$(lua 'system.wifi.connect("AndroidWifi")')"
sleep 15
check "connected" '\{"ssid":"AndroidWifi"\}' "$(lua 'system.wifi.current()')"
check "short password" 'nil ".*at least 8.*"' "$(lua 'system.wifi.connect("Potato test", "short")')"
check "connect out of range (accepted, saved)" true "$(lua 'system.wifi.connect("Potato test", "longenough")')"
check "forget it" true "$(lua 'system.wifi.forget("Potato test")')"
check "forget it twice" 'nil "This network is not saved."' "$(lua 'system.wifi.forget("Potato test")')"

# Settings screens. Home brings Potato back only once it is the home app.
for kind in location home apps main; do
    check "open settings: ${kind}" true "$(lua "system.openSettings('${kind}')")"
    sleep 2
    note "INFO focus: $(focus)"
    adb shell am start -n "${ACTIVITY}" >/dev/null
    sleep 2
done
check "installApk, missing file" 'nil "The update file is missing."' "$(lua 'system.installApk("/sdcard/potato/none.apk")')"
adb push "${APK}" "${DATA}/update.apk" >/dev/null
check "installApk" true "$(lua 'system.installApk("/sdcard/potato/update.apk")')"
sleep 5
note "INFO focus: $(focus)"
shot 03-install
adb shell input keyevent BACK
sleep 1
adb shell rm "${DATA}/update.apk"
adb shell am start -n "${ACTIVITY}" >/dev/null
sleep 2
check "request home role" true "$(lua 'system.requestHome()')"
sleep 4
note "INFO focus: $(focus)"
shot 04-request-home
adb shell input keyevent BACK
sleep 1

check "same process so far" "${pid}" "$(adb shell pidof "${PKG}" | tr -d '\r')"

# Home button. Potato was started as an ordinary app, so the first press makes
# Android start it again as the home app; from then on Lua hears every press.
adb shell cmd role add-role-holder android.app.role.HOME "${PKG}"
sleep 2
adb shell am start -n "${ACTIVITY}" >/dev/null
sleep 2
check "default home after" true "$(lua 'system.isDefaultHome()')"
for press in first second; do
    adb shell rm -f "${DATA}/home-pressed"
    adb shell am start -a android.settings.SETTINGS >/dev/null
    sleep 3
    adb shell input keyevent HOME
    sleep 4
    wait_for_app
    check "app answers after the ${press} Home press" 0 $?
    check "one activity after the ${press} Home press" 1 \
        "$(adb shell dumpsys activity activities | grep -c "Hist .*${PKG}/")"
done
grep -E "MainActivity.*(onNewIntent|replacing|onDestroy)|ActivityTaskManager.*START.*${PKG}" "${OUT}/logcat.txt" | tail -12
check "Home button opens Potato" ".*${PKG}.*" "$(focus)"
check "Lua sees HomePressed" yes "$(adb shell "[ -f ${DATA}/home-pressed ] && echo yes" | tr -d '\r')"
shot 05-after-home

# Coexistence and leaks.
check "no /sdcard/koreader" none "$(adb shell '[ -e /sdcard/koreader ] || echo none' | tr -d '\r')"
adb root >/dev/null
sleep 3
adb wait-for-device
check "secrets file exists" yes "$(adb shell "[ -f /data/data/${PKG}/shared_prefs/margin_secrets.xml ] && echo yes" | tr -d '\r')"
check "secret not on disk in plain text" none \
    "$(adb shell "grep -rl '${SECRET}' /data/data/${PKG} ${DATA} --include='*' | grep -v probe || echo none" | tr -d '\r')"

# Reboot: Potato must come up by itself as the home app, with its secret.
kill "${logcat_pid}" 2>/dev/null
adb reboot
sleep 10
adb wait-for-device
until [[ "$(adb shell getprop sys.boot_completed 2>/dev/null | tr -d '\r')" == 1 ]]; do sleep 2; done
adb logcat -v time >"${OUT}/logcat-reboot.txt" &
logcat_pid=$!
wait_for_app
check "starts by itself after a reboot" 0 $?
sleep 5
check "home after reboot" ".*${PKG}.*" "$(focus)"
check "secret survives a reboot" "\"${SECRET}\"" "$(lua 'system.secrets.get("api_key")')"
shot 06-after-reboot

sleep 1
kill "${logcat_pid}" 2>/dev/null
crashes="$(grep -hE "FATAL EXCEPTION|Fatal signal|Failed to run script|NativeThread.*(rror|ailed)|Uncaught exception|ANR in ${PKG}|JNI DETECTED ERROR" "${OUT}"/logcat*.txt | head -5)"
check "no crash in logcat" '' "${crashes}"
if [[ -n "${crashes}" ]]; then
    echo '--- app log before each crash'
    grep -hE -B25 "FATAL EXCEPTION|Failed to run script" "${OUT}"/logcat*.txt | grep -E "Potato|NativeThread|AndroidRuntime|SystemBridge|luajit" | tail -80 | cut -c1-300
fi

rm -f "${OUT}/.probe"
note "${failures} failure(s)"
exit $((failures > 0))
