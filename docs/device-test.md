# First test on the Boox

About 20 minutes. Note the number of anything that goes wrong; a photo helps most.

**Before you start.** Know your BookOrbit address, username and password. KOReader and Boox's own apps stay untouched, and you can go back to the Boox launcher at any time in Android's home app setting.

## Setup

1. Install the APK from the GitHub release and open Potato. Expect "Hi, I'm Potato." If you were signed in already, get there with Settings, the card with your name, Sign out; downloaded books stay.
2. **Sign in by typing.** Tap Sign in and enter address, username and password. If the device is offline, Potato offers Wi-Fi first. *The most important step: it hasn't run against a real server yet. If it fails, stop here and send me the message.*
3. Expect "Welcome, " and your name, then your covers. Tap Start reading.
4. Is KOReader or any other device still syncing? Potato should have left its sync login alone.
5. Settings (the menu icon at the top right), Device setup: do each step. The list ends with "Nothing left to peel."
6. Press Home from another app. The very first press may take a few seconds; after that Potato should appear at once, never the Boox launcher.
7. Restart the device. Potato should open by itself.

**With a file instead** (optional). Sign out, copy one of these to the device's top folder or Download, open Potato and tap "I have a sign-in file" (Potato may offer the file by itself). Allow file access if asked. Expect "Found your sign-in file" with your server's name; then Sign in.

8. `potato.txt`, with a BookOrbit API key that has *Read and write* access, *KOReader sync*, *book requests* and no expiry. Potato deletes the file afterwards.

   ```
   server=books.example.com
   key=bok_…
   ```

9. `bookorbit.koplugin.zip`, the KOReader plugin as BookOrbit gives it to you. Potato asks whether to delete it. Reading and syncing work; requesting books needs a sign-in with your password: do that now, in Settings, the card with your name, Sign in again.

## Reading

10. Tap a book with a cloud in Library. It should download and open. Turn pages by tap, swipe and the side buttons.
11. Tap the middle of the page, then Text. Change size, font and margins.
12. Swipe down from the top. Do brightness and warmth change the light? How does the colour look?
13. Hold a word and drag to the end of the sentence, tap Note and write one. Then tap the middle of the page and Home.
14. In the iOS app: are the position, the highlight and the note there?
15. Read further on iOS, then reopen the book on the Boox. It should offer to go there.
16. Put the device to sleep in a book and wake it. Same page? Is Wi-Fi back?

## The rest

17. Search for a book you don't have in Store, tap it and Request, approve it in BookOrbit, then sync (tap the clock, Sync now). It should download and say "New" on Home. Known gaps are listed in `docs/requests-plan.md`.
18. Settings, Sleep: choose 2 minutes and wait. Does it sleep on time?
19. Turn Wi-Fi off, read and highlight, turn it on, sync. Did both arrive?
20. How much does the screen flash, and does old text show through? "Clear the screen" in Settings, Text and page changes it.
21. Settings, Wi-Fi: allow location, turn Wi-Fi off and on, and join your network by typing its password. If Boox refuses, send me the message.

## Known about this build

- It's signed with a public test key. When the real key is in place, this build has to be uninstalled once before the next one installs.
- Test builds are prereleases, so Settings, Updates won't offer them.
