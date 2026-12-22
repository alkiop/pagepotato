# First test on the Boox

About 20 minutes. Note the number of anything that goes wrong; a photo helps most.

**Before you start.** In BookOrbit, make an API key with *Read and write* access, the *book requests* permission and no expiry (new keys last 90 days by default). Have your KOReader sync login at hand. KOReader and Boox's own apps stay untouched, and you can go back to the Boox launcher at any time in Android's home app setting.

To skip typing on the Boox, put a file named `potato.txt` in its top folder. Potato deletes it after signing in.

```
server=books.example.com
key=bok_…
username=your sync username
password=your sync password
```

## Setup

1. Install the APK from the GitHub release and open Potato.
2. **Wi-Fi.** Allow location, turn Wi-Fi off and on, join your network by typing its password. *The most important step: if Boox refuses, stop here and send me the message.*
3. Sign in, by hand or from the file.
4. Do the device setup list: home screen, files, sleep time, updates, gestures off.
5. Press Home from another app. The very first press may take a few seconds; after that Potato should appear at once, never the Boox launcher.
6. Restart the device. Potato should open by itself.

## Reading

7. Download a book from Library and open it. Turn pages by tap, swipe and the side buttons.
8. Tap the middle of the page. Change size, font and margins.
9. Swipe down from the top. Do brightness and warmth change the light? How does the colour look?
10. Highlight a sentence, add a note, and leave the book.
11. In the iOS app: are the position, the highlight and the note there?
12. Read further on iOS, then reopen the book on the Boox. It should offer to go there.
13. Put the device to sleep in a book and wake it. Same page? Is Wi-Fi back?

## The rest

14. Request a book in Store, approve it in BookOrbit, then sync. It should download and show "New". Known gaps are listed in `docs/requests-plan.md`.
15. Set the sleep time to 2 minutes and wait. Does it sleep on time?
16. Turn Wi-Fi off, read and highlight, turn it on, sync. Did both arrive?
17. How much does the screen flash, and does old text show through? "Clear the screen" in Settings, Reading changes it.

## Known about this build

- It's signed with a public test key. When the real key is in place, this build has to be uninstalled once before the next one installs.
- Test builds are prereleases, so Settings, Updates won't offer them.
