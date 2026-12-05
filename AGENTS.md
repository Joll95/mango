# Mango — agent guide

> `CLAUDE.md` is a symlink to this file.

Mango is an open-source iOS/iPadOS manga, comic and light novel reader (SwiftUI, iOS 26; the only dependency
is AMSMB2 for SMB). Its whole reason to exist: read the manga, comics and light novels you
already have, where they are — including straight off a NAS, without downloading a 300 MB volume to see page one.

It is Earmark's sibling (`../earmark`, the audiobook player) and deliberately shares its
architecture: derived library, JSON state keyed by stable ids, SMB via AMSMB2, xcodegen.

## iPad testing

Read [docs/ipad-testing.md](docs/ipad-testing.md) for regular-width reading/workspaces, native orientation preparation, fixture safety, and simulator videos. Check iPad mini portrait and iPad Pro landscape, and adapt to the available window. Capture native main display 1 and verify actual window/PNG geometry. Use `uv run` for Python helpers; keep `CLAUDE.md` linked to this file.

## iPhone Duo testing

Read [docs/iphone-duo-testing.md](docs/iphone-duo-testing.md) before Duo layout, pose, or recording work. Native `agent-device@0.21.20` hinge control is verified for open, book, and closed; use the scoped Duo toolchain and confirm angle plus app-visible geometry. A manual tabletop quarter-turn is verified; automated physical rotation remains unverified. Capture the lit panel explicitly and distinguish live continuity from saved-state reopening. Use `uv run` for Python helpers. Keep `CLAUDE.md` as the compatibility symlink to this file.

## Non-negotiables

- **Never copy, move, or rename the user's comics.** Sources are security-scoped bookmarks
  (`BookmarkStore`) or the app's own Documents folder. Start access on a picked or opened
  URL before `BookmarkStore.makeBookmark` and stop it after: a bookmark saved without it reads
  fine until the app is closed, then the folder is unreadable (issue #5, a folder in another
  app's storage on an iPad; the simulator keeps access either way, so only a device shows it). The only things Mango writes are cover
  thumbnails in Caches (`CoverStore`), covers the user picked in Application Support, and JSON
  in Application Support.
- **Move into Mango** (a comic in a folder the user picked → Mango's own folder) is the one
  move, and only when asked: ShelfKit's `LocalMove` (shared with Earmark) copies, checks every
  file arrived whole, and only then removes the original. A file already there counts as moved
  only if every byte matches — same size isn't proof — and a different one is never overwritten
  (ShelfKit's `LocalMoveTests`). Folders it empties go, up to the folder the user picked.
- **The only deletions are ones the user asks for, one at a time:** Remove Download (a copy in
  Mango's folder whose original is still on a NAS) and Find Duplicates (one copy of a comic
  that's on this device twice — confirmed, never the last copy, never on a NAS). Both check
  the file is inside its folder (`URL.isInside`) and hand its place, bookmarks and rating to
  the copy that stays.
- **Nothing leaves the device unless the user asks.** The one exception to "talks only to your
  NAS" is Find Cover / Look Up Series, which send the series name (and volume number) to
  MangaDex, AniList and Apple's iTunes Search API when tapped — never in the background. The
  privacy page (am2.biz/mango/privacy) says exactly this; change both together.
- **No donation / tip / rating prompts. Ever.**
- **Never read a whole archive to show one page.** `ZipReader` works over `RandomAccessReader`,
  so opening a `.cbz` costs a ~4 KB tail read plus the central directory whatever the file
  weighs, and each page after that is one ranged read. This is the property that makes reading
  off a NAS usable; `ZipReaderTests.testOpeningReadsOnlyTheTailNotTheWholeFile` guards it.
- **No `.cbr`.** RAR's only decoder is non-free and can't ship in a GPL-3 app. `ImageFileTypes`
  leaves it out on purpose and `LibraryScannerTests` pins that. Convert to `.cbz` NAS-side.
- Library contents are *derived* by scanning; user state (progress, overrides, chosen covers)
  lives in `LibraryState` keyed by the stable `Comic.id` and must survive rescans.

## Layout

```
Mango/
  App/            MangoApp (SwiftUI @main), AppEnvironment (composition root)
  Models/         Comic, Series, ReadingProgress, ReaderOptions (direction/mode/fit/spread),
                  LibrarySource, NASServer, LibraryState, ComicOverride, AppSettings
  Services/
    Archive/      RandomAccessReader (Local / Remote / Data) — the seam that makes local and
                  SMB identical; ZipReader (central directory + deflate over ranged reads),
                  ComicArchive protocol + Zip/PDF/Folder implementations, ArchiveOpener,
                  ImageDecoder (downsample on decode), ImageFileTypes
    Library/      BookmarkStore, LibraryStore (JSON, salvages a moved-aside library),
                  NameParser (real-world comic filename patterns), SeriesGrouper (pure logic),
                  LibraryScanner (local + SMB walks), CoverStore, LibraryModel (@MainActor
                  @Observable source of truth) + LibraryModel+Queries
    Network/      NASClient (AMSMB2 wrapper; bounded range reads only), KeychainStore
    Reader/       PageLoader (decode, LRU cache, prefetch), SpreadLayout (pure), ReaderEngine
  Views/          Root (TabView), Library (grid/list, series detail, edit), Reader (paged,
                  continuous, controls, zoom), Sources (folders + NAS setup), Settings
MangoTests/       XCTest: name parsing, grouping, zip reading, spreads, scanning, state compat
scripts/          make-fixtures.sh + render-pages.swift (sample comics), install-fixtures.sh,
                  generate-icon.py (gpt-image-2.5-flare; OAuth token first, then API key),
                  render-icon.swift (offline CoreGraphics fallback icon)
```

## Build / run / test

The project file is generated: edit `project.yml`, then `xcodegen generate` (`make gen`).

```bash
make run          # build + launch on the iPhone simulator (xcodebuildmcp)
make run-ipad     # same on iPad — spreads only show up on a wide screen
make test         # unit tests
make lint         # SwiftLint
make fixtures && make install-fixtures   # sample comics into "On My iPhone > Mango"
```

The fixtures cover every naming pattern `NameParser` knows plus all three archive kinds: a
multi-volume series, a series whose volumes are named only `v01.cbz` (series comes from the
folder), a standalone, scanlation bracket-tag naming, an unzipped folder of loose pages, a PDF,
and a double-page spread at page 5 of Berserk v1.

Device builds need a team: copy `Config/Signing.xcconfig.example` to `Config/Signing.xcconfig`.

## Conventions

- Swift 5 language mode with `SWIFT_STRICT_CONCURRENCY = complete`. Observable models are
  `@MainActor`; scanning, archive reading and decoding are `Sendable` structs and actors off
  main. Fix concurrency warnings, don't silence them — the SMB chunk callback is `@Sendable`,
  so accumulate into a locked box (`ChunkSink`), not a captured `var`.
- Logging: `os.Logger` via `Logger.<category>` (`Logger+Mango.swift`), `[scope]`-prefixed
  messages, timings via `Stopwatch`. Log boundaries, decisions, and every error with its inputs.
- Persisted types (`LibraryState` and everything inside it) must keep decoding files written by
  older builds: give new fields a default *and* decode them with `decodeIfPresent`, then add a
  case to `LibraryStateCompatTests`. `LibraryStore` moves an undecodable library aside and
  merges it back once a build can read it.
- **iCloud sync never plain-unions anything that can be deleted or cleared** — the other
  device still has it, so the next merge brings it back (deleted bookmarks and cleared ratings
  did). Bookmarks merge minus `LibraryState.deletedBookmarks` (tombstones, synced as
  `bookmarks.deleted.v1`, pruned at 180 days); ratings are latest-wins with dates
  (`ratings.v2`; v1 is only read, as the oldest). The rules are ShelfKit's `UnionSync`,
  `Tombstones` and `LatestWins`, wrapped in `CollectionSync` and tested there. Every key goes
  through ShelfKit's `CloudKeyValueStore` (unchanged writes skipped, iCloud's size cap respected).
- **Reading time** is `SessionRecorder` (time with a book open in front of you) into
  `ReadingSession`s kept on this device; what they add up to is ShelfKit's `ActivityStats`, and
  day totals sync as `activity.v1`, one slot per device, through ShelfKit's `DeviceActivity` —
  shared with Earmark's listening time, cards and all (`ActivityTimeView`, `ActivityHeatmap`,
  `ActivityHabitsView`).
- Heuristics live in `NameParser` and `SeriesGrouper` and are unit-tested. Changing a grouping
  rule means adding a case first.
- Shelf identity uses `normalizedForIdentity` (punctuation *removed*), not
  `normalizedForMatching` (punctuation becomes a word break, which is right for search and
  wrong for identity — it splits "JoJo's" from "JoJos").
- **Keep the UI like Earmark's.** Both apps share a look (Sources, a source's page, the
  Library's toolbar and Continue row, a series' page and Earmark's author and series pages,
  Stats); the pieces drawn identically are ShelfKit views.
  A change to one app's version of those screens goes to the other's too, and nothing either
  app can do is dropped to make them match.
- UI is native iOS 26 (Liquid Glass). `navigationDestination` must sit outside lazy containers
  or the links silently do nothing.
- **The process ignores SIGPIPE** (`BrokenPipes.ignore()`, first thing in `MangoApp.init`).
  libsmb2 writes to its socket with `writev` and no `SO_NOSIGPIPE`, so a write to a connection
  that was reset ends the app on the spot, with no crash report. On 2026-10-26 the NAS connection
  dropped while the phone sat locked, and the next chapter's read sent `NASClient`'s echo into
  it; launchd logged "exited due to SIGPIPE". Ignored, the echo throws and `ensureConnected`
  reconnects. `BrokenConnectionTests` pins it; `reset_proxy.py` reproduces it end to end
  (`scripts/nas-reader-ui`, `testNextChapterAfterTheConnectionWasResetKeepsReading`).
- **`ScreenAwake` is the only writer of `isIdleTimerDisabled`** (a SwiftLint rule enforces it).
  Readers hold it with `.keepsScreenAwake(_:as:)`, the transfer queue with `hold("transfers", _)`.
  When each wrote its own answer, the idle queue switched an open book's keep-awake off every
  time the app became active, and the phone dimmed and locked mid-chapter.

## When the phone says it crashed and there's no crash report

An app killed by a signal like SIGPIPE leaves no `.ips`, and neither does a quiet jetsam. The
phone's unified log still says how it ended. `idevicecrashreport`, `pymobiledevice3` (`uv tool
install pymobiledevice3`) and CoreDevice's own `devicectl` all reach the phone over Wi-Fi:

```bash
pymobiledevice3 syslog collect --udid <UDID> --start-time <unix time> phone.logarchive
# The archive lacks Info.plist; borrow one from any simulator's `log collect` output.
/usr/bin/log show --archive phone.logarchive --predicate 'eventMessage CONTAINS "com.vanities.mango"' \
  | grep "exited due to\|Process exited"
```

(`/usr/bin/log`: zsh has a `log` builtin.) Mango's own `.info` lines aren't kept on the phone.
SpringBoard's and runningboardd's lines are.

## The reader

- Reading order is always page order. Right-to-left is done by flipping `layoutDirection` on the
  pager, never by reversing the page array — progress, prefetch and the slider stay in one
  coordinate system.
- **A page's taps are `PageTapRecognizer`'s, never a simultaneous SwiftUI tap.** That one also
  fired for short quick swipes, so swiping back on the forward edge went back and forward again;
  and paired with a double tap it held every page turn for 350 ms. Edge taps now act on touch-up;
  only the middle waits for a double tap (`PageTaps`, `PageTapsTests`).
- **The pager has no `scrollPosition` binding.** It turns pages through `ScrollViewReader` and
  reads its page off the scroll offset while a finger moves it. SwiftUI scrolls back to the page
  the binding names whenever the pager changes size, and no way of keeping it current held up:
  an animated write pinned the pager (the next swipe was pulled straight back), an unanimated one
  at rest made a swipe back jump to the written page, and left stale after a tap turn, the status
  bar coming back with the controls (an iPad's pager is 32 pt shorter) put an earlier page on
  screen under the right counter. SwiftUI also scrolls back to the proxy's last target on the
  pager's next update, so at rest after a swipe the pager scrolls to where it is (or straightens
  a flick left between pages) and tells the engine a runloop later. The engine hears only at
  rest; the counter follows a swipe through `ReaderEngine.passingGroup`. A width change keeps the
  offset, so it scrolls back to the pager's page.
- `SpreadLayout` pairs pages like a printed book: cover alone, then 1-2, 3-4. A page wider than
  it is tall is a real double-page spread and takes the screen to itself, which re-syncs the
  pairing after it.
- `PageLoader` caps how many decoded pages it holds (`prefetch * 2 + 3`) *and* what they weigh
  (160 MB), dropping the ones behind you first. A 2000×3000 page is 24 MB decoded and a strip page
  can be 40 — holding a dozen gets the app killed. Its cache is keyed by page *and* sizing, so a
  layout switch can never be handed a page decoded for the other layout, whatever order the
  requests arrive in.
- Memory warnings purge everything but the visible page.
- **Crop margins** (`MarginTrimmer`) only ever cuts a side whose edge is near-white or
  near-black *and* flat, and only when that band ends inside `maxCutFraction` — a flat band that
  runs further is more likely a quiet or night panel, so that side is left whole. The trim flag
  is part of `PageLoader`'s cache key, like sizing. Paged reading only.
- The page grid's thumbnails live in their own small cache in `PageLoader`, so browsing them
  never evicts the pages being read. A cell reads only while it's on screen — SwiftUI cancels a
  cell's task as it scrolls away, and `PageLoader.thumbnail` checks that before touching the
  connection, in the cell's own task — and no more than three cells read at once, because each one
  is a whole page read on a connection that serialises its own I/O. Unbounded, a flick put the
  page you then tapped behind every cell it scrolled past; swiping felt fine because those pages
  had already been prefetched. A read already underway is never abandoned, and two asks for the
  same page share one read. `PageGridTests` pins all of it. Page tints are display-only view
  modifiers.

### Light novels

- A novel's place is a chapter (spine item) plus a fraction through it (`NovelEngine`); the
  book's percentage weights chapters by their byte size.
- **Chapters go by the book's own names** (`NovelContents`), read from its table of contents —
  EPUB 3's nav document, else the NCX (`EPUBDocument.tableOfContents`, lazily: the cover
  backfill doesn't pay for it). Spine documents the contents skip continue the named one before
  them (split chapters, illustration pages); anything before the first name is "Beginning". A
  book naming fewer than two documents keeps "Chapter N of M" — a scan's only entry can be its
  scan notes. Names are cached per `syncKey` in `LibraryState.novelChapterTitles` (local,
  derived) so cards, the widget and bookmark search say "Chapter 20" too. Numbering documents
  said "Chapter 23 of 26" on a page headed "Chapter 20".
- **Turn pages like a book** lays a chapter out in CSS columns one viewport wide
  (`NovelWebView.paginationCSS`), and the pager in `paginationScript` turns by scrolling the
  document. **A page is the body's width, never `window.innerWidth`.** That's the visual
  viewport, which iOS updates from the UI process after a viewport change: just after the
  reader's viewport tag goes in (chapters don't carry one, so they load at WebKit's 980 px
  default) it can still read 980 while every column is already the phone's 402. WebKit sends
  no `resize` event when that settles, nor when the tag itself takes effect, so a count taken
  then stuck — 9 pages of a 21-page chapter, and tap-to-turn skipped to the epilogue halfway
  through. The pager re-lays out when the body resizes (`ResizeObserver`) and re-measures
  before a turn leaves the chapter.
- The reader's place moves only on a turn or a jump, never on a layout pass: a pass while the
  chapter settles can count fewer pages than there are.
- **Links never navigate the reader's web view** (`Coordinator.decidePolicyFor`): another
  document in the book goes through `NovelEngine.openLink` like the chapter list (so Undo
  works), an anchor in the chapter turns the pager to its page, and anything outside the book
  opens in the browser. Left to WebKit, a book's own contents page swapped the chapter on screen
  while the engine kept counting the old one as the place.
- `NovelPaginationTests` runs the pager in real WebKit — chapters served by the scheme handler,
  taps, illustrations, a lagging visual viewport, a late viewport tag.

## Covers and names from online

- **Find Cover** (`CoverSearch`, `CoverPickerView`): MangaDex first — it has a cover for *each
  volume*, ranked Japanese original, then English; AniList for the series art; Apple Books for
  retail covers (filtered to comics by genre, since "Berserk" also finds paranormal romance).
  Results must contain every searched word in one of their titles (`isRelevant`) — catalogs
  answer loosely ("Power Leveling" for "Solo Leveling").
- **Look Up Series** (`SeriesLookup`, `SeriesLookupView`): AniList, retried without edition
  words ("Goodnight Punpun Omnibus" finds nothing, "Goodnight Punpun" does); the user picks the
  match; `LibraryState.renameSeries` writes an override on every volume *and* carries the shelf's
  direction and layout to the new key, and `LibraryModel.seriesRedirects` lets an open screen
  follow the shelf (its id is its name).
- **Apple Intelligence was tried and rejected** (2026-09-21, the on-device Foundation Models,
  iOS 26). On real names it called "Part 5 - Vento Aureo" *One Piece* — twice, the second time
  when told to use only what the file name says — read "Solo Leveling 180 - Epilogue 01" as
  volume 180, and "c00-02 (v01)" as chapter 2. `NameParser` gets all of those right. Don't
  add it back for naming without a grounding step that would make it redundant.
- Picked covers live in `CoverStore.customDirectory` (Application Support), told apart by a
  `custom-` id prefix; they can't be rebuilt from page one, so they must not be in Caches.
- **Cover ids must be stable across launches** — `CoverStore.stableHex` (FNV-1a), never
  `Hasher`, which is seeded per process: with it, every launch expected a different file,
  re-extracted covers on open and orphaned the old ones. A scan that reached every source
  (and isn't demo mode) sweeps unreferenced thumbnails.

### Long strips (webtoons, manhwa)

- **Detected, not configured.** On open, if the reader hasn't chosen a layout for the book,
  `PageLoader.looksLikeLongStrip(from:)` checks the page it's about to show (plus two more only
  if that one is tall — `PageShape`: height/width ≥ 2.2, most sampled pages tall). An ordinary
  book pays one page read, which is the page about to be drawn anyway: the bytes are kept and
  the first decode reuses them (`TallPageTests` pins this). A detection is saved in
  `LibraryState.longStripComicIDs` — not in `overrides`, because it isn't the user's choice, and
  the user's choice (`ReaderEngine.chooseMode`) always beats it.
- **A layout choice is series-wide**, like reading direction (`LibraryState.seriesMode`;
  precedence in `LibraryState.mode(for:defaultMode:)`: the book's own override, its series, a
  detection, the app default). Webtoon rips sliced into short pages (800×1280) never trip the
  2.2 ratio, so choosing Continuous once has to cover every chapter.
- **Decoded width-first** (`PageSizing.fitWidth`): bounding the longest edge makes an 800×12000
  strip 273 px wide. Width-first is capped by a 64 MB per-page budget, and pages taller than
  4096 px are drawn as stacked tiles (`ImageDecoder.tiles`, which share the bitmap) because GPUs
  refuse very tall textures.
- **Laid out at real heights before anything loads.** The engine sizes every page from its
  header (`ComicArchive.pageSize`: a PDF's media box, a 64 KB prefix of a zip entry — inflated
  as far as it goes if deflated — or a file header), the pages around the start before first
  layout and the rest in the background. Without it a page arriving shoves everything below it,
  and reopening at page 30 lands inside page 29 once that one fills in.
- **Position** is the page crossing a reading line near the top (`onGeometryChange`), tracked as
  a set so a page misplaced by the first layout pass can't stick. `scrollPosition(id:)` and
  `onAppear` both get this wrong. The strip's own reports go through `readingPage(_:)`; moves
  from the slider or a bookmark bump `jumpCount`, which is the only thing the strip scrolls for —
  otherwise it chases its own reports.
- A strip starts below the Dynamic Island and scrolls under it (no `ignoresSafeArea`), and
  scrolling past the end-of-chapter footer finishes the chapter, like the paged reader's empty
  trailing slot.
- Covers: a strip's cover is the top of page one cut to 2:3 (`CoverStore.coverImage`), and
  `CoverView` draws art as an overlay on a fixed 2:3 frame so no cover shape can resize a tile.

## App Lock

- The lock is ShelfKit's `AppLock`. It draws in a **window of its own** above the app's: an
  overlay on `RootView` sat *under* the full-screen reader, so the page being read showed
  straight through the lock and in the app switcher's snapshot. `RootView` only forwards
  `scenePhase` (with `initial: true`, which is what puts the lock up at launch).
- Testing it in the simulator needs Face ID enrolled and matched from the command line:
  `xcrun simctl spawn <udid> notifyutil -s com.apple.BiometricKit.enrollmentChanged '1'`, then
  `notifyutil -p com.apple.BiometricKit.enrollmentChanged`; `notifyutil -p
  com.apple.BiometricKit_Sim.pearl.match` passes a prompt. Set the lock back to Off afterwards.

## Hidden titles

Read [docs/hidden-titles.md](docs/hidden-titles.md) for bulk manga/novel selection,
session visibility, external surfaces, and verification. Saved hide flags remain in
`LibraryState`; the shared `HiddenContentSession` unlock must never be persisted.
Every hidden-title unlock must authenticate, independently of `settings.lockMode`.
Production uses ShelfKit's native authentication; injected authenticators are for
tests. Failed/cancelled authentication and backgrounding during a pending prompt
must leave titles concealed. Keep the Face ID usage description accurate.
Backgrounding relocks immediately, and three hours without activity also relocks.
Check expiry before recording return activity. `.inactive` covers snapshots but
must not relock during authentication. Readers and series pages must conceal on
relock; widgets and Siri must always use the public-only library. Keep the separate
shield window below ShelfKit's App Lock window. New volumes in a hidden series stay
hidden, and hiding must preserve the files and reading state. Cover these rules in
`HiddenContentSessionTests` and `HiddenLibraryTests`.

## Sources browser

- `SourceBrowserView` is a row per series (stacks as in the library, members by short name)
  with a ring for how much is in both places, and the series' volumes as number tiles when
  opened. Where each comic stands is worked out once per update (`Status`): asking
  `downloadedCopy(of:)` per tile is a scan of the library each, and made the first version
  quadratic.
- No `.searchable` there: its drawer shows and hides as the list's height changes, so the title
  jumped every time a series opened or closed.
- A bottom-bar `.status` item renders as a squeezed glass bubble on iOS 26 — the selection count
  goes in the navigation title instead, and the buttons carry their count and size.
- On a picked folder, comics can go up to the NAS but are never removed: only downloads in
  Mango's own folder are.

## Releasing

**Pushing to `main` is the release path.** An Xcode Cloud workflow builds it and distributes to
both the internal and external TestFlight groups automatically, so don't also upload by hand —
that just makes a duplicate build number.

Manual builds are for when Xcode Cloud isn't an option: `make archive && make upload`.

Pull requests run `.github/workflows/build_and_test.yml`: regenerate the project,
resolve the pinned packages, and run the full Mango suite on an iPhone simulator.
The job uploads the build log and result bundle. Merge only after this check passes;
Xcode Cloud remains the archive and TestFlight distribution path.

`make upload` deliberately does **not** pass the App Store Connect API key. With it, export uses
cloud signing, which that key isn't permitted for ("Cloud signing permission error / No profiles
for com.vanities.mango were found"), and there's no local Apple Distribution certificate to fall
back on — only Apple Development. Without the key, xcodebuild uses the Apple ID signed into
Xcode and uploads fine. The key is still correct for `archive` and for every `scripts/*.py` call.

`scripts/appstore.py` manages the listing (`setup`, `screenshots --replace --display-type`,
`review`, `submit`) and `scripts/testflight.py` the beta side (`status`, `beta-info`, `groups`).
Note the API rejects `APP_IPHONE_69`: a 6.9" capture (1320×2868) goes in the `APP_IPHONE_67`
slot, and 13" iPad (2752×2064) in `APP_IPAD_PRO_3GEN_129`.

### Screenshots

**Store screenshots are taken in demo mode, never from a real library** — someone else's
copyrighted covers don't belong on a store listing and neither does Adam's shelf.

```bash
make demo SIMID=<udid>    # generates ./demo-library, installs it, launches in demo mode
```

Demo mode (`-MangoDemoMode YES`, or the toggle at the bottom of Settings) makes the scan skip
every share and picked folder and read only the app's own folder. The user's sources stay
configured, just unscanned. `scripts/make-demo-library.py` generates the content: invented
series, generated pages, generated EPUBs, a long-strip series (Rooftop Garden), nothing anyone owns.

**Never put the Sources screen in a store screenshot** — it prints the NAS host address.

The earlier iPad screenshot workflow used two workarounds: when `simctl io screenshot`
returned a portrait framebuffer for a landscape app, rotate the PNG with `sips -r 90`; when
rotation was unavailable, temporarily narrow `UISupportedInterfaceOrientations~ipad` to
landscape only, build, capture, then restore it. These are device-specific workarounds, not a
claim that all simulator pose control is unavailable. For Duo, use the verified native hinge
commands and explicit display capture in [docs/iphone-duo-testing.md](docs/iphone-duo-testing.md).
Duo's manual physical quarter-turn is verified, including a native horizontal division.
Automated physical rotation remains unverified; image rotation does not rotate the device.
The current iPad capture prepares and verifies native orientation before recording; prefer
that workflow over the historical workarounds above.
