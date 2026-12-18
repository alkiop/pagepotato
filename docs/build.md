# Building the Android APK

## TL;DR

- **CI (works):** `.github/workflows/margin-android.yml` builds the arm64 APK on every push and PR, inside KOReader's official `koreader/koandroid:6.0.0-22.04` container, and uploads it as an artifact named `margin-android-arm64-<sha>`. First green run: [actions/runs/50316453307](https://github.com/alkiop/pagepotato/actions/runs/50316453307), about 7 minutes cold.
- **Claude Code cloud sandbox (blocked):** the toolchain works, but 25 of 52 third-party source downloads are refused by the sandbox's network allowlist (list below).
- **Locally:** `./kodev docker create android-arm64`, then run the same `make` steps as the workflow.

## What the workflow does

It mirrors upstream KOReader CI's `android-*` jobs (`.ci/build_jobs.yml`, `.github/workflows/build_matrix.yml`) but lives in its own file, so rebasing on upstream never conflicts.

1. Checkout with full history, then fetch upstream `koreader/koreader` tags. The fork has no tags, and `tools/describe.sh` needs them for a real version (`v2026.07.2-429-g…` instead of `v0000.00-0-g…`).
2. `git submodule update --init --recursive --depth 1`.
3. Start the build container with `./kodev docker create koreader/koandroid:6.0.0-22.04` (maps the runner uid/gid like upstream), `TARGET=android-arm64`.
4. `make download-all`, `make base`, `make --assume-old=base all`, `make --assume-old=all skeleton update`.
5. Print `aapt dump badging` into the job summary and upload the APK.

Download sources and ccache are cached between runs. Manual runs (`workflow_dispatch`) can pick `arm` instead of `arm64`.

First run's APK: `koreader-android-arm64-v2026.07.2-429-g21b0e5e4c_2026-12-18.apk`, 28.9 MiB, `package=org.koreader.launcher`, `minSdk 18`, `targetSdk 30`, `native-code arm64-v8a`. It's signed with **uber-apk-signer's embedded debug key** (signature v1/v2/v3 verified), so it installs on the device, but it isn't a release signature. Release signing with a keystore in Actions secrets is M6.

## Upstream's own CI in the fork

Upstream's `push_or_pr.yml` (lint + emulator tests + a dozen platforms) also runs on every push to the fork. On the first run, `Emulator (GCC)` failed one test, `spec/front/unit/version_spec.lua: "should get current version"`, for the same missing-tags reason. That's a fork setup issue, not a code problem. Options, for Prannoy to choose:

1. Push upstream's tags to the fork once: `git fetch https://github.com/koreader/koreader.git 'refs/tags/v*:refs/tags/v*' && git push origin --tags`. Fixes the test; future upstream rebases bring new tags along with the same command.
2. Disable `push_or_pr.yml` in the fork's Actions settings (UI only, no file change). It burns runner time on Kindle/Kobo/macOS builds we'll never ship.

I'd do both. Either way, the APK build doesn't depend on that workflow.

## Cloud sandbox attempt (M0 step 1)

Setup that worked: started `dockerd`, pulled `koreader/koandroid:6.0.0-22.04` (Docker Hub is reachable), initialised all submodules over git (github.com git transport is reachable), created the container with `--network=host` and the sandbox proxy's CA. The NDK r23c, SDK, JDK 17 and Gradle are all in the image.

`make download-all` (with `-k 0`, to collect every failure) then failed on **25 of 52** packages. The sandbox proxy answered `403` to:

**Non-GitHub hosts (not on the allowlist):**

| Host | Packages |
| --- | --- |
| `dkolf.de` (plain http) | dkjson |
| `download.gnome.org` | glib |
| `cloudflare.cdn.openbsd.org`, `cdn.openbsd.org` | openssh |
| `www.sqlite.org`, `www2.sqlite.org`, `www3.sqlite.org` | sqlite |
| `git.kernel.org` | i2c-tools (FBInk submodule) → fbink, fbdepth, libfbink_input |
| `gitlab.freedesktop.org` | libevdev (FBInk and KoboUSBMS submodule) → fbink, kobo-usbms |

**github.com archive tarballs** (`https://github.com/<owner>/<repo>/archive/...`). github.com is allowlisted for git, but the proxy refuses HTTPS archive downloads for repositories outside this session's scope, even though `git clone` of the same repos works.

brotli, cpu_features, dropbear, freetype2, leptonica, libpng, lpeg, luarocks, md4c, miniconv, proxy-libintl, sdcv, tesseract, tree-sitter, tree-sitter-c, utf8proc, xxhash.

To make the sandbox build work, the environment would need those seven hosts allowed, plus GitHub archive downloads for public repos. Not worth it: the Actions build is faster and is the source of truth. FBInk, KoboUSBMS and dropbear/openssh aren't even used on Android, but `download-all` fetches everything regardless of target.
