# M1 device test (optional, off by default)

Checks Margin's BookOrbit service against your real server from the Boox. It does nothing unless you create the files below. It downloads one book, pushes that book's *current* server position back unchanged (if the server has no position for the book, that step is skipped and says so; it never writes 0%), and lists requests. It never files a request and never changes your KOReader sync account. Needs the M1 APK (or any build containing `frontend/apps/margin/`), which installs as stock KOReader plus these modules.

1. Connect the Boox to Wi-Fi. In KOReader's data folder (the one holding `settings/`), create `margin-m1-test/credentials.lua`:
   ```lua
   return { server = "https://your-bookorbit", api_key = "bok_...", ko_username = "...", ko_password = "..." }
   ```
   Use the BookOrbit API key and your existing KOReader sync login. The password is hashed in memory; delete this file afterwards.
2. Create `patches/2-margin-m1-test.lua` in the same data folder:
   ```lua
   require("apps/margin/bookorbit/device_test").schedule()
   ```
3. Restart KOReader. After about 5 seconds a message lists each step as `ok` or `FAIL`; the same text is saved to `margin-m1-test/report.txt`.
4. Expected `ok` lines: server address, credentials, API key (your name), KOReader sync login, server capabilities, catalogue, download book, progress round trip, request list.
5. Clean up: delete `patches/2-margin-m1-test.lua` and `margin-m1-test/credentials.lua`.

Send back `report.txt` if any line says FAIL (it contains no secrets).
