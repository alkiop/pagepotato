# Design

The app should read like a well-set book page, not like an app. Whitespace and type carry the hierarchy; there is almost no furniture. Code for all of this: `frontend/apps/margin/theme.lua` (tokens) and `kit.lua` (widgets). Screens use those and nothing else.

Panel: 1264 x 1680, 300 ppi, Kaleido 3 (16 grays; colour at half resolution, so UI chrome never relies on it). Portrait.

**Reference: Kindle and Kobo.** When a layout question isn't answered here, do what a current Kindle Paperwhite or Kobo Libra does, then remove something. Literata stands in for Bookerly, which is Amazon's and can't be shipped; if the owner puts Bookerly files in the device's `fonts` folder, the reader offers it and it becomes the default reading face.

## Rules

1. **Two typefaces, two jobs.** Literata (serif) is for books and screen titles: anything an author wrote, or the name of the place you are in. Source Sans 3 is for the machine: labels, status, controls. Never swap them.
2. **Four grays.** Black, 0x55 for secondary text, 0xAA for borders and disabled, 0xDD for rules. No gray backgrounds behind text; it dithers.
3. **No boxes.** Group with space, separate with a hairline. No cards, rounded corners, shadows, pills or badges. The only frames are the hairline around a cover, a sheet's top edge, and a text field's underline.
4. **Words before icons.** An icon appears only where it is universal (back, search, Wi-Fi, battery, bookmark) or where a word would repeat on every row (not on this device). Tabs are words.
5. **One black thing.** At most one solid black element per screen: the primary action, or the active tab's bar. If two things want to be black, one of them is not primary.
6. **Say it once, plainly.** Sentence case. No exclamation marks, no "Oops", no ellipsis unless work is happening. Errors say what happened and what to do: "Can't reach your library. Check Wi-Fi, then try again."
7. **Nothing moves.** No spinners, scrolling or fades. Lists page. Work shows a static line ("Downloading, 40%") redrawn at most once a second.
8. **Every target is at least 90 px (48 dp).** The visible mark can be smaller; the touch area can't.

## Tokens

| Token | Value | Use |
| --- | --- | --- |
| `margin` | 34u (72 px) | left and right page margin |
| `gap.xs/s/m/l/xl` | 4 / 8 / 16 / 28 / 48u | spacing scale; nothing in between |
| `title` | Literata 28 | screen titles |
| `book_l` | Literata Bold 25 | title on Home hero and Book details |
| `book_m` | Literata 19 | titles in list rows |
| `body` | Source Sans 19 | rows, controls, paragraphs (descriptions use `prose`, Literata 17) |
| `strong` | Source Sans Semibold 19 | active control, section heading, button |
| `small` | Source Sans 16 | author, captions, status |

(u = `Screen:scaleBySize`, about 2.1 px on this panel.)

Covers are 2:3 in every layout. Artwork with another ratio is fitted and bottom-aligned, never cropped. A book without artwork gets a typographic cover: title and author in Literata on white, inside the hairline.

## Screens

**Tabs** (Home, Library, Requests, Settings): bottom bar, four words. Active word is semibold black with a 3u black bar above it; others 0x55. Only the four roots show tabs; pushed screens show a back chevron and a title. Depth never exceeds two.

**Home.** Status line: time left; sync, Wi-Fi, battery right. Hero: cover on the left at 40% of the width; right column has title, author, then at the bottom chapter, time left in it, a progress line and the percentage. The entire hero opens the book. Below: "Recently added", four covers with one-line captions; a fulfilled request says "New" in place of the author. Nothing in progress: the hero gives way to a second row of covers.

**Library.** Title; to its right search and the grid/list switch. One line of words below: All, On device, Finished, Collections, Series; the sort order sits at the right end. Grid is 4 x 3, list is 8 rows. Books not on the device carry a small down-arrow in the caption. Footer: "3 of 12", tappable halves. Swipe and page buttons turn pages.

**Book details.** Cover left, title/author/series right, primary button (Read, or Download) under them. Description in serif below, paged. Text actions at the bottom: Mark finished, Remove download.

**Requests.** Title and search field line. Below, "My requests": cover-less rows with title, author, and the status word at the right. Search results are the same row with "Request" at the right, or "In library" / "Requested".

**Settings.** One list of rows: label left, current value right in 0x55. Rows open a pushed screen or a sheet.

**Reader.** Page only. Footer: chapter title left, percentage right, `small`, 0x55; tap the footer to change nothing. Tap centre: a top bar (back, title, search, bookmark) and a bottom sheet (scrubber with chapter ticks, then Contents, Highlights, Aa, Light). Panels replace the bottom sheet; tapping the page closes everything.

**Sheets** rise from the bottom edge with a black hairline on top, white, full width. One at a time. Confirmations are sheets with a sentence and two words.

## Refresh

Entering or leaving a book, and switching tabs: `full` flash. Pushed screens: `flashui`. Everything else: `ui` on the changed region. Text entry: `fast`. Reader page turns follow the user's "full refresh every N pages".
