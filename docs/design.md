# Design

The app should read like a well-set book page, not like an app. Whitespace and type carry the hierarchy; there is almost no furniture. Code for all of this: `frontend/apps/margin/theme.lua` (tokens) and `kit.lua` (widgets). Screens use those and nothing else.

Panel: 1264 x 1680, 300 ppi, Kaleido 3 (16 grays; colour at half resolution, so UI chrome never relies on it). Portrait.

**Reference.** The look of the owner's existing BookOrbit plugin (bold slab titles, outlined pills, muted colour), with Kindle and Kobo manners: calm pages, one obvious action, nothing decorative. When a layout question isn't answered here, do what a current Kindle does, then remove something.

## Rules

1. **Type.** Bitter for the interface: bold for titles and headings, regular for everything else. Literata for long prose (descriptions, empty states) and as the default reading font. It stands in for Bookerly, which is Amazon's and can't be shipped; if the owner puts Bookerly in the device's `fonts` folder, the reader prefers it.
2. **Colour means something.** Blue: where you are, how far you are, what is new, what to tap, and the group names in Settings. Green: a day with reading. Maroon: the streak. Brown: reading time. Nothing else is coloured, and every colour must still read when the panel turns it gray, so state always has a word or a shape too.
3. **Outlines, not fills.** Pills for choices and actions, a rounded card only for a group that has to be read as one thing (streak, achievement, account, device setup). No shadows, no gradients, no gray backgrounds behind text; they dither. Never a card inside a card.
4. **One tinted blue pill per screen**: the primary action. Other pills stay white. What is switched on is tinted too: the selected part of a segment, and Sort and filter while a filter hides books.
5. **Rules separate sections; space separates everything else.**
6. **Say it once, plainly.** Sentence case. No exclamation marks, no "Oops", no ellipsis unless work is happening. Errors say what happened and what to do: "Can't reach your library. Check Wi-Fi, then try again."
7. **Nothing moves.** No spinners, scrolling or fades. Lists page. Work shows a static line ("Downloading, 40%") redrawn at most once a second.
8. **Every target is at least 90 px (48 dp).** The visible mark can be smaller; the touch area can't.
9. **The potato is the joke; the app is calm and exact.** It appears on the first-run pages and where there would otherwise be nothing, through `kit.empty`: the potato, one dry line, a plain sentence with the fact and what to do next, at most one button. "Nothing left to peel. This device is set up." At most one per screen, always still. Never in an error that costs the reader something, over content, or while reading.

## Tokens

Values live in `theme.lua`; this is what they're for.

| Token | Value | Use |
| --- | --- | --- |
| `margin` | 32u (68 px) | left and right page margin |
| `top` | 30u (64 px) | space above every page; `kit.Screen` adds it, screens don't |
| `touch` | 44u (92 px) | smallest side of a touch area |
| `gap.xs/s/m/l/xl` | 4 / 8 / 16 / 28 / 48u | spacing scale; nothing in between |
| `display` | Bitter Bold 38 | the one line of a first-run page |
| `title` | Bitter Bold 28 | screen titles, pushed ones too |
| `book_l` | Bitter Bold 22 | title on the Home hero and Book details |
| `book_m` | Bitter Bold 18 | titles in lists |
| `strong` / `body` | Bitter Bold / Regular 18 | headings, buttons / rows, controls |
| `small` / `small_strong` | Bitter / Bitter Bold 15 | subtitles, authors, status / progress and New under covers |
| `toolbar` | Bitter 21 | the "Aa" in the reader, as tall as the icons beside it |
| `caption` | Bitter Bold 13 | titles under covers, group names in Settings |
| `prose` | Literata 17 | descriptions, notes on empty pages |
| `black`, `secondary`, `border`, `rule` | 0x00, 0x55, 0xAA, 0xBB | text, quiet text, cover outlines, hairlines |

(u = `Screen:scaleBySize`, about 2.1 px on this panel.)

Covers are 2:3 in every layout. Artwork with another ratio is fitted and bottom-aligned, never cropped. A book without artwork gets a typographic cover, or in a list row just its first letter.

## Screens

**First run.** Three pages, no tabs, no step counter.

- *Welcome*: the potato, "Hi, I'm Potato.", Sign in, and under it the quiet "I have a sign-in file". A file Potato can already see is offered without asking.
- *Sign in*: "Where are your books?" with address, username and password as ruled lines; tapping one opens it, and its button leads through the empty ones, then signs in. An error sits under its field, whose line thickens. "No password?" offers an API key or a sign-in file. Offline, a sheet offers Choose Wi-Fi and carries on afterwards.
- *Sign-in file*: "Found your sign-in file" names the server before anything is used. Without file access it asks "May I look for it?"; without a file it says how to make one. `potato.txt` is deleted after signing in; for the zip Potato asks.
- *Library ready*: "Welcome, name.", then up to eight covers, four across, and Start reading. If the books don't arrive: the reason, Try again (or Choose Wi-Fi), Continue without.

**Account** (the card on top of Settings). Name, server, Sign in again (the same sign-in page), Sign out. After the plugin zip, a note says that requesting books needs a sign-in with a password.

**Device setup** (in Settings, and a card on Home that can be dismissed). What Android and Boox want done by hand: home screen, files, sleep time, updates, gestures. A row says Set up, then shows a check.

**Header** (the four tabs): bold title, a gray subtitle under it; right: Wi-Fi, battery and clock (tap for quick settings), search (your library), menu (opens Settings). The battery is a drawing without a number; Settings, Sleep has the percentage. **Tab bar**: Home, Library, Goals, Store, icon over word; the active one is blue with a blue bar above. **Pushed screens** have a back chevron and a title, no tabs. Aim for at most two of them on top of a tab.

**Home.** "Good evening, name" and the date, with "Syncing" or "Not synced" after it when that is so. Three things, top to bottom:

- *Continue reading*: cover, title, author, progress bar, "Chapter 3, 30%" and at the right "5h 7m left" in the book, Resume. With no book under way, the potato takes this place.
- *Device card*: "Finish setting up this device", Not now, Set up. Gone for good after Not now, or once Potato is the home screen and gestures are off.
- *One shelf of four* with a segment, Recently added / Want to read, and See all. A book that just arrived says New under its title.

Tapping a book opens it, holding it shows its details.

**Library.** Subtitle "73 books, newest first". Under it the segment Books / Collections and, for books, the pill Sort and filter. That is one sheet: sort by Newest, Title or Author; show All, Reading, On this device, Not downloaded or Finished, each with its count; Covers or List; Done. The page changes once, when the sheet closes.

- *Covers*: 4 x 2. Under each the bold title on two lines, then the author's surname (`kit.surname` keeps particles: "Le Guin") and at the right a check, New or the percentage, and a cloud when the book isn't on the device.
- *List*: eight rows with small cover, title, the authors' full names after the same cloud, and the state in words.
- *Collections*: collections, then series, each with its number of books. A row opens its books as a pushed page.

Tapping a book opens it, downloading it first if needed. Holding it offers Book details, Mark finished and Remove download. Pager "< Page 1 of 9 >".

**Book details.** Cover left; title, authors and series right, and under them the progress and the primary pill (Download, Read or Resume). Description in Literata, paged. Two white pills at the bottom: Mark finished, and Remove download when there is one.

**Goals.** Streak card (count left; the week, today's minutes and longest streak right), yearly goal with the covers of finished books, time read by month, next and latest achievement. Edit goals pill in the header row opens a sheet with two sliders. Before there is anything to count: the potato and Set a goal.

**Store.** Top to bottom: a search field, the row My requests, and From your library, a shelf of four with Get or Read under each cover and See all, then genres in three columns.

*Search* is one field for title, author or ISBN. It looks in your own library first; Request another then asks BookOrbit's sources, which happens by itself when the library has nothing. Results say By title or By author, with the other search at the right end, and each row says Request, Requested or In library.

*My requests* sums up in its row ("1 on the way, 2 waiting") and opens its own page: your requests with their status in words: Not sent yet, Waiting, Approved, On its way, Being checked, Ready, Declined, Cancelled, Couldn't get it. Plain text at the right edge, no colour, icon or percentage; tapping a row gives the sentence behind the word, for a book on its way with how much has arrived.

*Without an API key* (signed in with the plugin zip) your own library works as usual. The row says Sign in to use; My requests and Request another show one page that explains why, with Sign in.

**Requests, for people who approve them.** Only for accounts that may; nobody else sees a trace of it. The Store's row counts them ("5 to handle"). The My requests page gets To handle (5) at its right, which swaps the list for everybody's waiting requests, oldest first, "Author · for Name" under the title. Approve? opens a sheet: who asks for what, their note in quotes, where it goes (a choice when there are several libraries), Decline and Approve. Declining offers a reason and needs none. If someone else was faster, Potato says so and shows the list as it is. If the right is withdrawn, it says that once and the list is gone.

**Copies.** For people who may choose one: a request that waits for a copy says Choose a copy and opens a page of what BookOrbit found, best first. A row is the source's own title, the score as a plain number at the right, and one gray line: source, format, size, at most one warning. The source's name is shortened to fit, never the rest. "Format not stated" is said, a missing size is left out. A row opens a sheet with the score in sentences and Get this copy. Refused: the reason in one sentence, and the row says Already tried. Search again asks for another title. No filters, sorting or colours for good and bad scores.

An account and key that may choose copies for their own requests see Choose a copy instead of Request when asking for a book; it files the request and opens the copies. Everyone else sees only Request. Leaving without choosing keeps it in My requests as Choose a copy. It is never sent later: without a connection Potato says so.

**Right book?** The same people see this word when BookOrbit holds a file back. The sheet says what was asked for and what arrived, with Wrong book and Keep it. What needs more than those two words is finished in BookOrbit on the web, and the sheet says so.

**Settings.** One page. On top a card with the reader's initial, name and last sync; it opens Account. Under it three groups, each a small blue word over its rows:

- *Device*: Wi-Fi, Light, Sleep, Device setup
- *Reading*: Text and page, Request books in
- *Potato*: Sync, Storage, Updates, About

Rows: label left, current value and chevron right. They open a pushed screen. Request books in: a checklist of languages, chosen ones first, at least one stays on.

**Reader.** Page only, with a quiet footer (none in PDFs and comics): chapter left, percentage right. Tapping its left end changes the chapter to the time left, the page, or nothing. A first page that is only a picture is the cover: it fills the screen, without a footer. Everything follows the Kindle's map, so nothing has to be learned:

- *Tap the top or centre*: one toolbar and one place bar. The toolbar is a single row of icons with a small word under each: Home at the left; Text (its icon is "Aa"), Contents, Notes, Search, Bookmark at the right. The place bar at the bottom holds only where you are: chapter and time left in it, scrubber with chapter ticks, "Page 38 of 84" and "45%". After a jump, "Back to page 12" takes the left end. Tap the page to close both. On a bookmarked page the button reads "Marked" and the page carries a solid ribbon.
- *The Back key* does what the place bar offers, and otherwise leaves the book. It never goes back to the cover.
- *Holding a word* closes any bar and selects the word.
- *Swipe down from the top*, on any screen: quick settings, a sheet from the top edge with brightness, warmth, Wi-Fi, Sync now, All settings. The same sheet opens from the status icons on the tabs. Light lives here and nowhere else in the reader.
- *Text*: one bottom sheet, no sub-pages. Size as a small A and a large A with steps between; font names each in its own face; line spacing, margins, alignment and weight as rows of two or three pictured choices. The page above changes at once. PDFs and comics only have White edges: Trimmed or Shown.
- *Select text*: a small bar of icons with words appears next to the selection, above it or below it, never over it: Highlight, Note, Copy, and Look up when a dictionary is installed. Tapping a highlight shows the same bar with Note and Remove.
- *Notes list*: tapping a row goes to the page. Editing and removing happen from the highlight itself, or by holding the row.
- *Holding Home* in the toolbar asks for the developer PIN and opens KOReader's own menus. It does nothing until a PIN is set by holding the version in Settings, About.

The toolbar's six are the most actions visible at any time.

**Sheets** rise from the bottom edge with a black line on top, white, full width; quick settings comes from the top edge. One at a time. Confirmations are sheets with a sentence and one or two words.

## Refresh

Entering or leaving a book, and switching tabs: `full` flash. Pushed screens: `flashui`. Everything else: `ui` on the changed region. Text entry: `fast`. Reader page turns follow the user's "full refresh every N pages".
