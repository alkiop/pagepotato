# Design

The app should read like a well-set book page, not like an app. Whitespace and type carry the hierarchy; there is almost no furniture. Code for all of this: `frontend/apps/margin/theme.lua` (tokens) and `kit.lua` (widgets). Screens use those and nothing else.

Panel: 1264 x 1680, 300 ppi, Kaleido 3 (16 grays; colour at half resolution, so UI chrome never relies on it). Portrait.

**Reference.** The look of the owner's existing BookOrbit plugin (bold slab titles, outlined pills, muted colour), with Kindle and Kobo manners: calm pages, one obvious action, nothing decorative. When a layout question isn't answered here, do what a current Kindle does, then remove something.

## Rules

1. **Type.** Bitter for the interface: bold for titles and headings, regular for everything else. Literata for long prose (descriptions, empty states) and as the default reading font. It stands in for Bookerly, which is Amazon's and can't be shipped; if the owner puts Bookerly in the device's `fonts` folder, the reader prefers it.
2. **Colour means something.** Blue: where you are, how far you are, the primary action. Green: done or on the device. Maroon: the streak. Brown: reading time. Nothing else is coloured, and every colour must still read when the panel turns it gray, so state always has a word or a shape too.
3. **Outlines, not fills.** Pills for choices and actions, a rounded card only for a group that has to be read as one thing (streak, achievement). No shadows, no gradients, no gray backgrounds behind text; they dither. Never a card inside a card.
4. **One tinted blue pill per screen**: the primary action. Other pills stay white. Selected segments are tinted too, but have no outline of their own.
5. **Rules separate sections; space separates everything else.**
6. **Say it once, plainly.** Sentence case. No exclamation marks, no "Oops", no ellipsis unless work is happening. Errors say what happened and what to do: "Can't reach your library. Check Wi-Fi, then try again."
7. **Nothing moves.** No spinners, scrolling or fades. Lists page. Work shows a static line ("Downloading, 40%") redrawn at most once a second.
8. **Every target is at least 90 px (48 dp).** The visible mark can be smaller; the touch area can't.
9. **The potato is the joke; the app is calm and exact.** It appears only on pages that would otherwise be empty, through `kit.empty`: the potato, one dry line, a plain sentence with the fact and what to do next, at most one button. "Nothing left to peel. This device is set up." At most one per screen, always still. Never in an error that costs the reader something, over content, or while reading.

## Tokens

Values live in `theme.lua`; this is what they're for.

| Token | Value | Use |
| --- | --- | --- |
| `margin` | 32u (68 px) | left and right page margin |
| `top` | 30u (64 px) | space above every page; `kit.Screen` adds it, screens don't |
| `gap.xs/s/m/l/xl` | 4 / 8 / 16 / 28 / 48u | spacing scale; nothing in between |
| `display` | Bitter Bold 38 | the one line of a first-run page |
| `title` | Bitter Bold 28 | screen titles |
| `book_l` | Bitter Bold 22 | title on the Home hero and Book details |
| `book_m` | Bitter Bold 18 | titles in lists, pushed-screen titles |
| `strong` / `body` | Bitter Bold / Regular 18 | headings, buttons / rows, controls |
| `small` | Bitter 15 | subtitles, authors, status |
| `caption` | Bitter Bold 13 | titles under small covers |
| `prose` | Literata 17 | descriptions |
| `black`, `secondary`, `border`, `rule` | 0x00, 0x55, 0xAA, 0xBB | text, quiet text, cover outlines, hairlines |

(u = `Screen:scaleBySize`, about 2.1 px on this panel.)

Covers are 2:3 in every layout. Artwork with another ratio is fitted and bottom-aligned, never cropped. A book without artwork gets a typographic cover.

## Screens

**First run.** Three pages, no tabs, no step counter.

- *Welcome*: the potato, "Hi, I'm Potato.", Sign in, and under it the quiet "I have a sign-in file". A file Potato can already see is offered without asking.
- *Sign in*: "Where are your books?" with address, username and password as ruled lines; tapping one opens it, and its button leads through the empty ones, then signs in. An error sits under its field, whose line thickens. "No password?" offers an API key or a sign-in file. Offline, a sheet offers Choose Wi-Fi and carries on afterwards.
- *Sign-in file*: "Found your sign-in file" names the server before anything is used. Without file access it asks "May I look for it?"; without a file it says how to make one. `potato.txt` is deleted after signing in; for the zip Potato asks.
- *Library ready*: "Welcome, name.", then up to eight covers, four across, and Start reading. If the books don't arrive: the reason, Try again (or Choose Wi-Fi), Continue without.

**Account** (in Settings). Name, server, Sign in again (the same sign-in page), Sign out. After the plugin zip, a note says that requesting books needs a sign-in with a password.

**Device setup** (in Settings, and a card on Home that can be dismissed). What Android and Boox want done by hand: home screen, files, sleep time, updates, gestures. A row says Set up, then shows a check.

**Header** (the four tabs): bold title, a subtitle under it; right: Wi-Fi, battery, clock (tap for sync, Wi-Fi, settings), search, menu (opens Settings). **Tab bar**: Home, Library, Goals, Store, icon over word; the active one is blue with a blue bar above. **Pushed screens** have a back chevron and a title, no tabs. Depth never exceeds two.

**Home.** "Good evening, name" and the date. Continue reading: cover, title, author, progress bar, "Chapter 3 · 30% · 5h 7m left", Resume. A rule. Recently added, six covers, See all. A rule. Want to read, six covers.

**Library.** Subtitle "73 books · Recently added". Books / Lists segment, a filter pill ("All 73"), and at the right the sort pill and list/grid toggle. Grid 3 x 3 with centred bold title and author; a book that isn't on the device has a "Not downloaded" pill over the foot of its cover. Pager "< 1 of 9 >".

**Book details.** Cover left, title, author, series right, primary pill (Read or Download) under them. Description in Literata, paged. Quiet actions at the bottom.

**Goals.** Streak card (count left; the week, today's minutes and longest streak right), yearly goal, time read by month, next achievement. Edit goals pill in the header row.

**Store.** Discover / Requests / Uploads segment, search field. Discover: a shelf of four with Get or On device, genres. Requests: results and your requests with their status in words: Waiting, Approved, On its way, Being checked, Ready, Declined, Couldn't get it. Plain text at the right edge, no colour, icon or percentage; tapping a row gives the sentence behind the word, for a book on its way with how much has arrived. Results say By title or By author, with the other search at the right end.

**Requests, for people who approve them.** Only for accounts that may; nobody else sees a trace of it. My requests gets To handle (5) at its right, which swaps the list for everybody's waiting requests, oldest first, "Author · for Name" under the title. Approve? opens a sheet: who asks for what, their note in quotes, where it goes (a choice when there are several libraries), Decline and Approve. Declining offers a reason and needs none. If someone else was faster, Potato says so and shows the list as it is. If the right is withdrawn, it says that once and the list is gone.

**Copies.** For people who may choose one: a request that waits for a copy says Choose a copy and opens a page of what BookOrbit found, best first. A row is the source's own title, the score as a plain number at the right, and one gray line: source, format, size, at most one warning. The source's name is shortened to fit, never the rest. "Format not stated" is said, a missing size is left out. A row opens a sheet with the score in sentences and Get this copy. Refused: the reason in one sentence, and the row says Already tried. Search again asks for another title. No filters, sorting or colours for good and bad scores.

An account and key that may choose copies for their own requests see Choose a copy instead of Request when asking for a book; it files the request and opens the copies. Everyone else sees only Request. Leaving without choosing keeps it in My requests as Choose a copy. It is never sent later: without a connection Potato says so.

**Right book?** The same people see this word when BookOrbit holds a file back. The sheet says what was asked for and what arrived, with Wrong book and Keep it. What needs more than those two words is finished in BookOrbit on the web, and the sheet says so.

**Settings.** Rows: label left, current value right. Rows open a pushed screen or a sheet. Request books in: a checklist of languages, chosen ones first, at least one stays on.

**Reader.** Page only, with a quiet footer. Everything follows the Kindle's map, so nothing has to be learned:

- *Tap the top or centre*: one toolbar and one place bar. The toolbar is a single row of icons with a small word under each: Back at the left; Aa, Contents, Notes, Search, Bookmark at the right. The place bar at the bottom holds only where you are: chapter, scrubber with chapter ticks, "Page 38 of 84 · 45%", and after a jump, a way back to the page you left. No actions there. Tap the page to close both.
- *Swipe down from the top*, on any screen: quick settings, a sheet from the top edge with brightness, warmth, Wi-Fi, Sync now, All settings. The same sheet opens from the status icons on the tabs. Light lives here and nowhere else in the reader.
- *Aa*: one bottom sheet, no sub-pages. Size as a small A and a large A with steps between; font names each in its own face; spacing, margins and alignment as rows of three or so pictured choices. The page above changes at once.
- *Select text*: a small bar of icons with words appears next to the selection, above it or below it, never over it: Highlight, Note, Copy, and Look up when a dictionary is installed. Tapping a highlight shows the same bar with Note and Remove.
- *Notes list*: tapping a row goes to the page. Editing and removing happen from the highlight itself, or by holding the row.

At most five actions are visible at any time.

**Sheets** rise from the bottom edge with a black line on top, white, full width. One at a time. Confirmations are sheets with a sentence and two words.

## Refresh

Entering or leaving a book, and switching tabs: `full` flash. Pushed screens: `flashui`. Everything else: `ui` on the changed region. Text entry: `fast`. Reader page turns follow the user's "full refresh every N pages".
