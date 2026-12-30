# Changelog

All notable changes to the Soliplex frontend app are documented here.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/).
Versions follow the `version+build` scheme from `pubspec.yaml`, bumped via
`dart run tool/bump_version.dart`.

## [Unreleased]

### Fixed

- The web app completes a sign-in only when the callback returns the value
  created for that sign-in. A callback with tokens but another value, or none,
  shows an error and leaves the sign-in in progress able to finish. A second
  sign-in in another tab replaces the first. The first one's callback is then
  rejected. A web sign-in in progress during the upgrade has to be started
  again.
- The inactivity limit counts the time a device sleeps, a browser tab is
  frozen, or the app is closed. If the limit passes during that time, the
  app signs out without a warning as soon as it starts, resumes or receives
  input, and within 10 seconds of a wake that brings none of these. An app
  that stays open still shows the warning first. The next
  sign-in asks for credentials. Before the limit, a restart keeps the
  session and the time that is left. The limit covers expired sessions too.
  A saved activity time that is missing, or over a minute in the future,
  counts as past the limit. Each signed-in user therefore signs in once
  more after the upgrade.

## [0.125.0+116] - 2026-12-23

### Added

- While the PDF viewer fetches a file, it says it is waiting for the
  server, then shows how much has arrived, then says it is preparing the
  pages. A bar fills against the file's size when the response or the file
  listing states one. Otherwise, or once the bytes received pass that
  size, the viewer counts the bytes beside a spinner. A linked PDF shows
  "Opening" until it is ready. Closing the viewer, or opening another file
  in it, stops the download. A download that runs past its deadline says
  it took too long, beside Retry. A file over the viewer's 50 MB limit
  stops downloading once its response states a size over the limit, or
  once more than 50 MB have arrived.
- `soliplex_client`: `HttpTransport.download` fetches a file and reports
  the bytes received after each chunk, with the response's
  `Content-Length`. One deadline, 600 s by default, runs from the call to
  the last byte, the wait for a connection slot included. At the deadline
  the request is aborted, and the timeout names how far the download got.
  `SoliplexApi.getRagDocumentFile`, `getRoomUploadFile`,
  `getThreadUploadFile` and `getThreadWorkdirFile` take an `onProgress`.
- In the PDF viewer's search, F3 steps to the next match. Shift+Enter and
  Shift+F3 step to the previous one. On a Mac keyboard, F3 may need Fn
  held. Escape closes the search and keeps the cited passage marked.
- Cmd+F on macOS and iOS, and Ctrl+F elsewhere, opens the PDF viewer's
  search while focus is in the viewer. A viewer in a dialog, on a page of
  its own or in full screen takes focus as it opens. A click on a spot in
  the viewer that takes no focus of its own puts focus in the viewer,
  unless a text field such as the composer holds it. Typing after such a
  click reaches the composer, unless the page held focus before it. Focus
  in the viewer's search field or page stays there as the viewer moves
  between the side of the chat and a dialog or full screen. A move between
  a dialog and full screen leaves focus on the viewer, and Cmd+F or Ctrl+F
  puts it back in the search. With the search open, the same keys select
  the query.
- Cmd+G on macOS and iOS, and Ctrl+G elsewhere, steps to the next match
  in the PDF viewer's search. With Shift, it steps to the previous one.
  The keys work anywhere in the viewer while the search is open.
- In the PDF viewer's search, screen readers announce the result as it
  changes, such as "Match 2 of 5" or "No matches". The Linux build makes
  no announcement.
- The Preferences screen has a "Send full message history" switch, off by
  default. It sends the whole conversation with each message, for
  troubleshooting. A change applies from the next request.
- `soliplex_agent`: `AgentRuntime` takes an optional `sendFullHistory`,
  read for each run. If it returns true, the run sends the whole
  transcript.
- **Library consumers:** `soliplex_design`'s `SoliplexInput` takes an
  `onEditingComplete` callback. It replaces the field's default handling
  of a submit, which can move focus off the field.

### Changed

- **Breaking:** each run sends only the messages added since its parent
  run, and the backend fills in the rest from the history it stores. This
  needs a backend with soliplex/soliplex#1622, so upgrade the backend
  first. An older backend answers without the thread's context and reports
  no error, unless "Send full message history" is on.
- The parent a run names is the newest run in the conversation whose
  `RUN_FINISHED` or `RUN_ERROR` arrived. A run that was stopped, cut off or
  refused is not a parent, so its message is sent again with the next one.
- **Breaking:** **Library consumers:** `soliplex_agent`'s
  `AgentLlmProvider` requires a `storesRuns` getter. Return true when the
  backend stores runs and fills in a parent's history, and false to receive
  the whole transcript on every run.
- `soliplex_client`: a refused file download reads at most 4096 bytes of
  its error body, for at most 2 seconds, and its `ApiException.body` is
  null.
- `soliplex_client`: `DartHttpClient` and `CupertinoHttpClient` abort a
  GET or HEAD when its `CancelToken` is cancelled. The abort frees the
  request's connection, and the call throws `CancelledException`. A
  buffered request with any other method runs to completion. An abort that
  the token did not cause, such as one from closing the client on the web,
  throws `NetworkException`.
- The diagnostics screen's requests pane shows a cancelled request or
  stream as cancelled, in neutral colours, with the cancel's reason. The
  Errors filter leaves it out, and a cancelled run keeps the events that
  arrived before the cancel. A download stopped at its deadline timed out,
  so it shows as an error, reading "Download deadline passed". A
  downloaded JSON body that does not parse, such as one too large to keep
  whole, is not shown.
- **Library consumers:** `soliplex_client` and `soliplex_client_native`
  require `http` 1.7.0 or later. `soliplex_client_native` also requires
  `cupertino_http` 2.3.0 or later.
- A cited passage in the PDF viewer has a pale green tint round a pale
  blue anchor. The context's tint leaves out the anchor, so the tints never
  stack.
- Two bars run left of each column a cited passage spans, lined up with
  the start of the column's leftmost line of text: a blue bar beside the
  anchor, next to the text, and a green bar beside the whole passage, one
  lane further out. In a PDF that does not allow copying, the page's text
  is not loaded, so the bars line up with the column's leftmost box until
  a search loads that page's text.
- Search matches in the PDF viewer are outlined in purple with no fill, so
  they show over a citation. The current match has an amber fill, a thick
  dark outline and a marker in the left margin. The citation tints leave
  it out, so it shows the same amber on plain text and inside a citation.
- A PDF text selection is blue at 30 % outside a citation. Inside one it
  inverts the page, so it never reads as a citation. Selection handles are
  opaque, with a white outline.
- Links in the PDF viewer carry no tint. The PDF's own styling marks
  them, and a mouse gets the hand cursor over them.
- Bars, outlines and the current match's marker keep their width on screen
  at any zoom. Each holds 3:1 or better against paper and the citation
  tints (WCAG 1.4.11), and text under a tint or a selection holds 4.5:1 or
  better (WCAG 1.4.3).
- **Breaking:** **Library consumers:** `soliplex_design`'s
  `PaperHighlights` adds `selectionInCitation`, `citationContext`,
  `citationAnchor`, `citationBar`, `citationAnchorBar`,
  `searchMatchOutline`, `searchCurrentMatch` and
  `searchCurrentMatchOutline`, and drops `match` and `activeMatch`.
  `selection` is `#0947AB` at 30 %.
- **Show indexed text** marks each block with a bracket just right of its
  text. The text stays clear. While it is on, a tap on a bracket opens its
  block, on every page. A screen reader finds a button for each block. The
  chosen block's bracket is heavier. Each page with indexed text carries an
  "Indexed: whole page" badge at its top-left corner. Brackets keep their
  width on screen at any zoom. A gutter narrower than a bracket puts it over
  the next block's text.
- **Breaking:** **Library consumers:** `soliplex_design`'s
  `PaperHighlights` adds `textBlockBracket` (`#92400E`) and drops `context`
  and `activeMatchOutline`.
- The on-screen keyboard's action key in the PDF viewer's search is the
  Search action.
- A reply that a newer message was sent without stays out of later messages to
  the assistant, and a reload does not put it back. The reply stays on screen
  with a note under it: "A newer message was sent without this reply, so the
  assistant didn't see it."
- "Run cancelled" shows under the partial reply of a stopped run.
- The composer, the suggestions and the A2UI forms take a message once the
  thread's load ends. They stay shut while a lost connection hides the newest
  run, until a retry reads the thread. A load that fails another way leaves them
  open. A banner says why the load failed, and offers a retry when one can help.
- **Breaking:** **Library consumers:** `soliplex_client`'s
  `SoliplexApi.getThreadHistory` is `getThreadRuns`. It returns a `RunStore` of
  `RunRecord`s and folds nothing. `RunStore.read` gives the `ThreadHistory` and
  takes the observer.
- **Breaking:** **Library consumers:** `ThreadHistory.runInProgress` is
  `runInProgressId`, a run id. `ThreadHistory.unusedInitialRunId` is on
  `RunStore`.
- **Breaking:** **Library consumers:** `TerminalReason` adds `leftOut`, and
  `NoResponseTile` adds the `leftOut` factory. `RunFold.cancelled` takes `at`,
  the time of the stop. `RunFold.pausedForClientTools` takes no argument.
- **Breaking:** **Library consumers:** `soliplex_agent`'s `ThreadState` holds the
  thread's `RunStore` as `runs`, in place of `history`. `ThreadState.load`
  merges a load into it, in place of `AgentRuntime.seedThreadHistory`.
  `AgentRuntime.follow` takes a `runId`.
- **Library consumers:** `AgentSuccess.output` is the last text of the run it
  names, and empty when that run wrote none.

### Removed

- **Breaking:** **Library consumers:** `soliplex_client`'s
  `HttpTransport.requestBytes` is removed. A file download uses
  `HttpTransport.download`, which sends a GET and takes no headers.
- **Breaking:** **Library consumers:** `soliplex_client`'s `RunInProgress`,
  `RunEventBundle` and `ThreadHistory.runs` are removed.

### Fixed

- Enter in the PDF viewer's search, and the on-screen keyboard's Search
  action, keep focus in the search field and the keyboard open. The next press
  steps to the next match.
- The default palettes' error red meets WCAG AA contrast in both themes.
  Error text and error borders read at 4.5:1 or better on the page, on
  cards and inputs, and in dialogs. The light error red is `#BE123C`. The
  dark error red is `#F87171`.
- Solid destructive buttons in dark mode carry dark text.
- Selecting a server in the lobby keeps the server list in its order:
  signed-in servers, then signed-out ones, then servers without sign-in,
  alphabetical within each group. The selected server stays in its place.
- A streamed request refused with 401, such as the start of an agent run,
  refreshes the token and retries once, as a buffered request does.
- A token refresh that throws fails the request with that error. The
  error is not also reported as uncaught.
- The diagnostics screen labels a stream "SSE" only when its request
  accepts `text/event-stream`. Any other stream shows its method and its
  response headers and body, as a buffered request does.
- The diagnostics screen records a streamed binary response, such as a
  PDF, as `<binary body: N bytes>`. It does not decode or keep the bytes.
- After a stop or a lost connection, a reload no longer shows a turn twice or
  drops a question.
- A run that resumes after a client tool is followed when the thread is opened
  again.
- A message sent after a thread's first message failed or was stopped stays in
  the thread after a reload.
- The "New messages" line no longer appears above a message the user just sent.

## [0.124.0+115] - 2026-12-16

### Added

- **Hide the thread list:** on tablet and desktop widths, a button at the
  left of the room header hides the thread list beside the chat and shows it
  again, giving the conversation the room. The choice is kept across
  restarts. The rooms rail stays, and its dot still marks the room when
  another of its threads is unread. Hiding and showing keeps what you typed
  and where you had scrolled.
- **Expand the PDF viewer:** beside the chat, a button in the viewer's header
  hides the thread list and widens the viewer to three quarters of the
  space, or keeps a wider split you dragged to; the chat never narrows below
  360 px. Moving the divider while expanded adjusts the split. The button
  then reads Reset layout, as it does wherever expanding would change
  nothing: it goes back to the default split, with the thread list as you
  left it. Closing the PDF while expanded does the same; while expanded,
  the threads button also goes back to the default split, and shows the
  thread list.
  Expanding leaves the stored thread list choice alone, and keeps what you
  typed and where you had scrolled.
- **Full screen PDF viewer:** on windows 600 px and wider, Full screen in the
  header of a conversation's PDF viewer shows the open PDF as a page filling
  the window. It works from beside the chat and from the viewer's dialog. Exit
  full screen, Escape and Android's Back button leave it with the PDF open.
  The viewer returns beside the chat, or to its dialog where the chat has no
  room beside it. A full screen page narrowed below 600 px acts as any page
  there, so Back closes the PDF. Back to chat on the Added to your message
  notice also leaves full screen. Where the viewer cannot sit beside the chat,
  the PDF closes. Close closes the PDF. The page, zoom, search and password
  carry over. So do what you typed and where you had scrolled. An expanded
  layout stays expanded.

### Changed

- **PDF viewer header:** Zoom out and Zoom in are buttons in the header.
  More sits just before Close. A Copy file name button sits right of the
  title. The title shows its whole name on hover. When the header is
  narrow, View, Download, Search, Full screen and Expand move into More in
  that order.
  The next to move is the last of them in the row. The title keeps at
  least 120 px while any of them is still in the header. More shows only
  when it has an entry. Zoom shows disabled until the document opens. So
  does View, where cited pages, a passage or indexed text is given. Once
  the document opens, View stays where the document has a View option.
  View is absent while the page says why the document did not open. When
  none of the cited pages is in the document, View still lists Only cited
  pages, fixed off, with a note saying why. While Download is in More, a
  notice under the header says a download asked for in the viewer runs,
  then that it saved.
- Dependencies are upgraded to the newest versions the existing constraints
  allow, among them `file_picker` 13.6.3 (`file_picker_darwin` 2.7.1),
  `flutter_svg` 2.5.1, `crypto` 3.0.8, `flutter_markdown_plus` 1.1.0 and
  `flutter_riverpod` 3.5.0.
- The Docker image's base images move to newer builds of the same tags:
  nginx 1.31.10 (from 1.31.7) and a November rebuild of Ubuntu 24.04 for the
  builder.
- **Library consumers:** `file_picker` now needs 13.6.1 or newer, which brings
  `file_picker_darwin` 2.7.0 or newer and Flutter 3.41. The direct
  `file_picker_darwin` dependency is gone, since `file_picker` now requires a
  version that keeps its temporary files in a directory of its own.
- **Library consumers:** `better_player_web` is held below 1.7.0. On 1.7.0 a
  video's expanded and fullscreen views show their controls over no picture
  on the web.

### Fixed

- A PDF shown over the chat because the window was too narrow moves beside
  the chat once the window is wide enough for both. One shown as a full page
  becomes a dialog once the window is wide enough for one. It waits for
  anything open over it, such as a menu or a password prompt, to close
  first.
- A PDF that moves beside the chat or over it as the window resizes stays
  where you were reading. It is not downloaded again. A PDF with a password
  does not ask for it again.
- A PDF beside the chat no longer covers the sign-out warning, or any other
  screen open over the room, when the window narrows. It opens over the chat
  once that screen closes.
- On iOS, saving a file or a diagnostics report no longer leaves a temporary
  copy of it on the device until the next launch.
- On Android, saving over an existing file no longer leaves the end of its
  old content behind when the new file is shorter.
- On the web, a picked file the browser hands over late is no longer lost.
- The PDF viewer beside the chat no longer leaves the chat 8 px narrower
  than its 360 px minimum: the divider between them is now counted, and a
  content area too narrow for both and the divider opens the viewer in a
  dialog.
- A dialog or a PDF shown over a screen no longer stays on top when browser
  Back or Forward, an edited URL, or a redirect leads to a different screen.
  This includes leaving a room when its server disconnects.
- Moving to another room closes the dialogs and the PDF shown over the room.
  Moving to another thread, or back to the room, closes a PDF of the left
  thread's files or citations, and anything opened over it. Other PDFs and
  dialogs stay.
- The sign-out warning shows again when something else takes it down, such
  as a route change. The session no longer ends at its deadline with the
  warning unseen.
- When a room opens its first thread, or a first send creates one, the move
  no longer adds a browser history entry, so Back leaves the room. A page
  opened over the room just before that move closes instead of turning into
  a second copy of the room.
- A dialog that finishes saving after another screen opened over it, or
  while it is closing, closes only itself. It no longer closes the screen on
  top or the one beneath.
- A room's info, a quiz, or a server's versions page no longer keeps showing
  the previous one when only its room, quiz or server changes in the URL.

## [0.123.0+114] - 2026-12-11

### Added

- **A2UI surfaces inside the reply:** an agent can place a surface between
  the paragraphs of its reply, where an `a2ui` fenced block names it, instead
  of under the reply. A surface no reply places stays under the reply of the
  run that showed it. A later answer can place an earlier surface again: it
  is drawn there, keeping what you typed, and its earlier place says "Shown
  elsewhere in this conversation." A reply naming a surface the agent never
  showed says "Part of this answer is missing." While a reply streams, a
  place whose surface has not arrived yet shimmers. A surface from a turn
  you have moved past, by submitting it or by typing an answer, stays on screen but takes
  no input. Copying a reply copies each surface it places as a JSON block of
  its A2UI messages. The backend's placement support (soliplex-a2ui) is
  needed.
- `soliplex_a2ui`: `a2uiPlacedSurfaceIds` reads the surface ids a reply
  places, and `markA2uiPlacements` marks each placing fence for a renderer.
  `A2uiSurfaceStore` finds the activity that created a surface id
  (`messageIdOfSurface`), the surface id an activity creates
  (`surfaceIdOf`), and a reply as a reader copies it (`copyableText`).
- **Contents** for a tagged PDF without a readable outline, from the headings its
  structure tags mark (H1 to H6), nested by their level. Tried after the
  outline and before headings detected in the indexed text, so it also
  serves a PDF that isn't indexed. A heading whose place on its page can't
  be found goes where the heading before it on that page starts, or with
  none there to the page's top; the Contents marks the last heading before
  it whose place is known instead.
- A bar along the top of the PDF viewer shows how far down the pages shown
  you have scrolled. Screen readers read it as "Reading progress" and its
  percentage.
- While the PDF viewer opens a document and reads its contents, a dimmed,
  shimmering contents icon, labelled "Reading contents", holds the Contents
  button's place in the header. It turns into the Contents button when the
  document has contents, or into the PDF icon when it has none, they can't
  be read, or the document can't be opened.

### Changed

- The PDF viewer opens a citation on the whole document: *Only cited
  pages* starts off, and is in the View menu to turn on.
- The PDF viewer keeps the reader's zoom when it goes to a citation or a
  link in the document. A citation, a Contents entry or a link puts its
  place a little below and in from the view's top-left corner, or its
  page's edge at the view's edge when the place is nearer that edge. A
  page, Page Up and Page Down put the page's top at the view's top.
- The PDF viewer reads where you are on a line a little below the view's
  top, or on its bottom edge at the document's end. The page number shown
  is the page there, and the Contents marks the entry jumped to until the
  view moves, then the heading that starts nearest at or above it. Page Up
  and Page Down step from the page on the line, and the view keeps its
  place on that page when *Only cited pages* changes.
- `soliplex_a2ui`: a surface id belongs to the first activity the app
  receives that creates it, as A2UI refuses a second `createSurface` for a
  surface that exists. A later activity creating the same id is refused: it
  shows "Part of this answer could not be shown.", and a warning names both
  activities. Two
  activities could share a surface id before.
- **Breaking:** **Library consumers:** the `pubspec.yaml` Flutter floor
  rises to 3.50.0 (Dart 3.14), which pdfrx needs from 3.0.1 on; the app
  moves to pdfrx 3.5.0 for its tagged-structure API. `pdfrx` 3.5.0 and
  `pdfrx_engine` 0.10.5 are pinned exactly; an app that pins either
  package itself must follow. Flutter 3.50 deprecates
  `package:flutter/material.dart`; the analyzer's `deprecated_member_use`
  is off until #789 moves to `material_ui`. An app moving to Flutter 3.50
  must also move its own Android build to Gradle 9.5.0, the Android Gradle
  Plugin 9.3.1 and Kotlin 2.4.20, dropping the `kotlin-android` plugin from
  its app module and setting `kotlin { compilerOptions }` in place of
  `kotlinOptions`, as Flutter 3.50 refuses Gradle 8.14. It must also drop a
  macOS `Podfile` `post_install` that forces pods below macOS 12.0.
- CI builds and tests with Flutter 3.50.2. The Android build uses Gradle
  9.5.0, the Android Gradle Plugin 9.3.1 and Kotlin 2.4.20, as Flutter 3.50
  requires.

### Fixed

- The macOS app builds with Xcode 27: its pods take the app's deployment
  target, not the macOS 10.15 that Xcode 27 rejects.
- The PDF viewer's Contents leaves out an outline entry whose destination
  names no page of the document, keeping the entries under it, and a
  heading detected in indexed text on a page the file lacks, and logs
  their pages. A link in the document to no page of it is logged and goes
  nowhere.
- The PDF viewer reads an encrypted PDF's copy permission from its copy
  bit, not its print bit (pdfrx #908), on iOS, macOS, Android, Windows and
  Linux. A PDF that allows printing but forbids copying is no longer
  selectable, copyable or askable about; one that forbids printing but
  allows copying now is. On the web pdfrx still drops an encrypted PDF's
  permissions, so every one stays selectable.

## [0.122.0+113] - 2026-12-07

### Added

- **Interactive answers (A2UI):** a room's agent can show a card, a list or
  a form under its reply, drawn in the app's own style. Pressing a button on
  one sends what you entered back to the agent as your next turn, shown as a
  chip naming what you did and the values sent. Surfaces stay in the thread
  and come back when you reopen it. They take no input while a reply is
  running. A form that could be built only in part, such as one that refers
  to a part the agent never sent, is shown read-only with "This could not be
  shown in full, so it takes no input"; one that could not be built at all,
  or that the app rejects, is replaced by "Part of this answer could not be
  shown". A button whose press sends nothing, as when the agent's action has
  no name or a value it would send cannot be worked out, says "This button
  could not send its action", and the form stays usable. A rejected form is
  logged for diagnostics. A button that opens an address first shows the
  whole address and opens it only when you confirm, since the agent can
  build the address from what you typed; if your device reports it couldn't
  open it, a banner says so (a browser never reports that). A reply that is
  only surfaces shows them under the assistant's name; a run that failed or
  was cancelled still says so beside them, and a finished one with any
  surface not shown in full still says it finished without a response and
  offers "Report a problem". In the open thread, a form whose send fails
  before the agent receives it says so in the error banner, and that it can
  be sent again unless the backend refused you; if your sign-in expired, you
  are sent to sign in and fill the form in again. Such a failure leaves a
  log record naming the action and the surface, never the values entered.
  The backend's A2UI support (soliplex#1564) is needed.
- `soliplex_a2ui`, a new workspace package that renders A2UI surfaces sent as
  AG-UI activities; the only package that imports `a2ui_flutter`.
- `soliplex_agent`: `AgentRuntime.spawn` takes `a2uiUserAction`, a turn
  answering a user's action on a surface. `soliplex_client`: `TextMessage`
  keeps a user message's AG-UI `name`, and `a2uiActionMessage` builds the
  action message the backend stores.

### Fixed

- Opening a PDF no longer logs a false "Response body redaction failed"
  error; the diagnostics requests pane shows a PDF or
  `application/octet-stream` response body as a byte count, and a text
  response in another charset as text, with the bytes it can't read
  replaced.
- In the PDF viewer, Page Down onto the last page, opening at it and a
  Contents heading on it show the page's top rather than its end.
- A PDF page that fits the viewer's width keeps fitting it when the viewer
  narrows or widens, as when Contents opens and closes, rather than being
  clipped; a zoom the reader chose is kept.
- The PDF viewer's "Scanned pages" hint shows only when a scanned page has
  a paragraph to tap; when none has, the diagnostics log says so.
- Copying PDF text across a page boundary, from the menu or with Cmd/Ctrl+C,
  puts a line break between the pages instead of running them together.
  When the copy fails, the diagnostics log says so, and the menu's Copy
  keeps the selection for another try.
- The PDF text menu over a selection keeps Copy and Ask about this when the
  selection starts on a scanned page with a stray page number, and, on
  touch screens, when the menu opens by itself with a scanned page just
  above the selection; both showed only "This page has no text to select."
- The questions before deleting a room's file, downloading one and removing
  a server scroll when too long for the screen, as with a long file name,
  rather than being cut off, and their text can be selected and copied.

## [0.121.1+112] - 2026-12-03

### Added

- **View source PDF** on a citation opens the cited document itself in the
  PDF viewer, at the cited passage: the cited chunks' paragraphs are
  highlighted and outlined. A strip names the citation and steps between the
  thread's other citations of the same document. The passage is marked a
  paragraph or block at a time, never finer. When a passage can't be
  marked, the strip says so and the viewer opens at the citation's page.
  This needs a server with the document file and boxes routes; for a
  document the server serves no PDF of, the cited pages open as the server
  renders them.
- **Only cited pages:** a cited PDF opens showing just the pages its
  citations in the thread come from; the header says how many it shows. A
  **View** menu turns that off, and offers **Show context** (a fainter wash
  on the rest of what the answer drew on) and **Show indexed text** (a frame
  on every block the server indexed, to spot text it missed). Page Up, Page
  Down and Space step between the pages shown. Search still covers the whole
  document: going to a match on a hidden page shows every page.
- **OCR text** for scanned pages of a cited PDF. Where a page has no text of
  its own, tapping a paragraph shows the text the server read from the scan
  when it ingested it, to select, copy, or ask about; a line under the header
  says so. Text is recovered a paragraph at a time, so it is not selected by
  dragging across the page. This needs a server with the document text
  route.
- **Open** (eye icon) on the room's documents, in **Filter documents** and in
  room info, opens a document indexed from a PDF in the viewer, with
  **Show indexed text** and the OCR text of its scanned pages. When the
  server serves no PDF of it, the viewer says none is available.
- **Contents** in the PDF viewer, for a PDF with an outline (bookmarks):
  its headings as a tree, beside the document on a wide pane and in a sheet
  on a narrow one. Tapping a heading goes to it, and the heading being read
  is marked. Going to one on a page *Only cited pages* hides shows every
  page.
- **Contents** for an indexed PDF without an outline, from the headings the
  server found when it indexed the document, scanned pages included: nested
  by their numbering where most are numbered, else by their size and
  indent. The panel says the headings were detected automatically.

### Changed

- The PDF viewer shows that a PDF is opening until it is ready to read,
  including while a linked PDF downloads, rather than a blank pane.
- In a PDF search, *Next match* on the last match goes to the first, and
  *Previous match* on the first goes to the last, instead of doing nothing.
- In a PDF that doesn't allow copying its text, the text can no longer be
  selected, since it could be neither copied nor asked about; the text
  menu (long press or right-click) says "This PDF doesn't allow copying
  its text.", or over a page with no text, that it has none.

### Fixed

- Tapping a citation, a quote card or a file whose PDF is already open goes
  back to its page and passage, wherever the viewer was scrolled since,
  instead of doing nothing.
- The PDF viewer's text menu on a page with no text of its own, such as a
  scan, says "This page has no text to select." and offers nothing else,
  where its items acted only on other pages' text, out of sight. On a
  scanned page with paragraphs to tap it adds "Tap a paragraph to read its
  scanned text." In a PDF with no text at all it says "There is no text to
  select."
- On the web, right-clicking a PDF page before clicking into it no longer
  opens the browser's own menu over the viewer's.

## [0.121.0+111] - 2026-12-01

### Changed

- The client speaks AG-UI protocol 1.0, through the `ag_ui` 1.0 SDK, and
  declares it on every run's input. It still works with a backend on
  protocol 0.x. A tool result may arrive as a list of parts, and the thread
  history keeps those parts when it sends them back.
- An activity snapshot whose content is not a JSON object now fails when it
  is decoded, rather than when it is applied. It still shows as a dropped
  event and the run goes on, although AG-UI 1.0 says such a value fails the
  run.
- Decoding is stricter. A state or activity delta with a malformed JSON Patch
  operation is dropped whole, where the bad operation alone used to be
  skipped, and an event whose timestamp is not a whole number is dropped.
  Either shows as a dropped event. The soliplex backend sends neither.
- The retired `THINKING_*` events are skipped rather than decoded. A thread
  an older backend stored with them replays without them, as before, since
  their reasoning was never shown, and logs one warning per run.
- A run whose model reasons logs one warning that the reasoning's encrypted
  value is dropped. The client does not send reasoning back to the backend,
  so the value has no message to travel with.
- **Breaking:** **Library consumers:** `soliplex_client` re-exports the
  `ag_ui` 1.0 SDK, pinned to a commit of `github.com/soliplex/ag-ui` until it
  is published. Its `ThinkingStartEvent`, `ThinkingEndEvent`, the
  `ThinkingTextMessage*Event` classes, `ThinkingContentEvent` and
  `BinaryInputContent` are gone; `ToolMessage.content` and
  `ToolCallResultEvent.content` may be a list of parts (`messageContent`);
  `TextMessageStartEvent.role` is nullable; and `ActivitySnapshotEvent.content`
  is a `Map<String, dynamic>`. AG-UI's new `TextPart`, `ImagePart` and
  `FileSource` are exported as `AguiTextPart`, `AguiImagePart` and
  `AguiFileSource`.

## [0.120.0+110] - 2026-11-24

### Added

- A PDF viewer. It opens room and thread uploads (from the files panel and
  room info), workspace PDFs, and `.pdf` links in answers. A link to the
  server's own uploads is fetched with your login; any other link is loaded
  without credentials. On a wide window it opens in a resizable pane beside
  the chat; otherwise as a dialog, or as a full page on a phone. It has
  search, zoom, Download, a password prompt, and a 50 MB limit.
- **Ask about this:** select text in a PDF and use the button or the context
  menu. The selection becomes a chip above the composer and is sent ahead of
  your message as a quote, which shows as a card in the sent message. Tapping
  a chip or a card reopens the PDF at its page.
- Highlight colours for marks on a document page (`PaperHighlights` in
  `soliplex_design`), kept legible on the always-white page in both themes.
- **Library consumers:** the viewer renders with PDFium, which on the web is
  `assets/packages/pdfrx/assets/pdfium.wasm` (about 5 MB, fetched the first
  time a PDF opens). A fork's web server must serve it as `application/wasm`;
  `nginx/nginx.conf` shows the caching and compression we use.
- Uploaded files, room and thread, can be previewed and downloaded from the
  files panel, and room uploads from the room info screen, as workspace files
  can: tap a file to preview it (a PDF opens in the PDF viewer), or use its
  Preview and Download actions.
- `soliplex_client`: `SoliplexApi.getRoomUploadFile` and `getThreadUploadFile`
  fetch an uploaded file's bytes, and `ServedFile` is the interface
  `FileUpload` and `WorkdirFile` share (name, directory, size).
- **Reload room configs:** a server's administrators can reload its room
  configs from the lobby, so added, removed and edited rooms take effect
  without a restart. The lobby then refreshes the server's rooms and says
  what changed. A server running several workers can't reload in place and
  is reported as needing a restart. A reload started before opening a room
  still reports how it went.
- `soliplex_client`: `SoliplexApi.reloadRoomConfigs` reloads the
  installation's room configs and answers the rooms it added, removed and
  changed as a `RoomConfigsReloaded`.

### Changed

- On mobile and the web, downloading a file listed over 100 MB asks first: a
  download holds the whole file in memory before saving it, and a device
  without enough memory for it can close the app.
- A file listed over 5 MB is no longer fetched to preview: the preview shows
  the too-large page straight away.
- A preview that fails to load says why, in the words a failed download uses,
  and a 403, like a 404, offers no Retry.
- The room's upload and workspace notices above the composer wrap to a
  second line rather than cut off a long message, such as a file's name.

### Fixed

- `soliplex_client`: `SoliplexApi.getRoomPolicy` and `getThreadWorkdirFile`
  report an invalid argument through the `Future` they return, as every
  other `SoliplexApi` method does, instead of throwing before returning one.

## [0.119.1+109] - 2026-11-20

### Changed

- Plain-text workdir files (`.txt`, `.log`, `.ini`, `.cfg`, `.conf`) show as
  monospace text, line for line, instead of being rendered as markdown.
- Viewer titles can be selected and copied: the code, SVG and JSON label,
  the workdir preview's file name and position, the cited page viewer's
  document title, and the document metadata and tool or skill parameters
  dialog titles. A copied workdir file name is the name as written.
- SVGs, in chat and in the workdir, have a Preview / Source switch and a copy
  button. In the workdir, a broken SVG shows a notice with its source below
  instead of a "looks corrupt" page. In chat it shows the broken-image icon
  with the notice beside it, and its source is behind the Source switch.
  While a reply is still streaming, a broken SVG shows no notice until the
  reply finishes; a partial SVG that happens to parse does render.
- On web, SVGs are drawn by the browser, as an image, so mermaid arrowheads,
  drop shadows, HTML labels and italic text show, and `<style>` sheets apply
  in full. Drawn as an image, an SVG runs no script and fetches nothing
  external. An SVG the browser rejects (it is stricter about XML, such as a
  missing `xmlns` or an HTML entity like `&nbsp;`) is drawn as on iOS,
  Android and desktop instead. A deployment with a content security policy
  needs `img-src` (or `default-src`) to allow `data:`; otherwise every SVG
  is drawn that way.
- JSON code blocks in chat and `.json` files in the workdir have a Tree /
  Source switch and open on Source. Invalid JSON shows its source under a
  neutral notice, and empty JSON says "This JSON is empty."; while a reply
  is still streaming, either notice waits until it finishes.
- JSON trees, including those in diagnostics and dropped events, quote and
  escape strings and colour keys and values in the highlighted source's
  colours. In chat and diagnostics, a drag can select across a tree's rows
  instead of stopping at one; text copied that way runs the rows together,
  so use Copy or the Source view to copy a whole block.
- Screen readers announce a JSON block as "JSON" rather than "Code block in
  json". In the light theme, JSON keys (and HTML/XML attribute names and
  YAML keys) are coloured, as they already were in the dark theme.
- Code and JSON over 100 KiB, in chat or in the workdir, show as plain text
  under a notice, without highlighting or a tree view, as does JSON whose
  formatted form would be over that size. JSON nested more than 100 levels
  deep shows its highlighted source under a notice, without a tree view.
- A workdir `.json` file is shown formatted, with every string, key and
  number as written: `1e2` stays `1e2`, escapes stay escaped, duplicate keys
  are kept, and long integers keep every digit.
- Every other place JSON is shown uses the same viewer, with a header, a
  copy button and, when the JSON parses, a Tree / Source switch: room info
  values, diagnostics request and response bodies (labelled "Body"), stream
  events, tool-call arguments and state snapshots and deltas, dropped-event
  payloads, the execution timeline's tool arguments (labelled "Arguments")
  and activity content, and, in chat, the arguments of tools the app runs
  itself. Tool results stay plain text, as do timeline arguments that carry
  a `script`, `code`, `query` or `command` string, which show that string,
  and timeline arguments still streaming in that don't parse yet.
  Diagnostics' JSON / Raw switch becomes Tree / Source, and its source is
  highlighted. A dropped event's payload that couldn't be parsed is
  highlighted, without the invalid-JSON notice; diagnostics tool-call
  arguments that don't parse show under that notice.
- In the execution timeline, a long JSON block shows its header and first 8
  lines until "Show more"; collapsed tree nodes stay collapsed when it is
  expanded.

### Fixed

- Code blocks in chat and code and text files in the workdir can be selected,
  not only copied; in chat they join the message's drag-selection (#389).
- A JSON tree no longer shows the string `"42"` as a number or `"null"` as
  null: values are coloured by their real type.
- A `.json` file containing a number beyond the range of a double (such as
  `1e999`) opens instead of failing with an error. Diagnostics tool-call
  arguments and the execution timeline's tool arguments and activity content
  holding such a number show too.
- A JSON tree in diagnostics or a dropped event no longer fails to draw on
  iOS, Android and desktop when a string holds an unpaired surrogate
  (`"\ud800"`).
- SVGs styled by a `<style>` sheet, such as mermaid diagrams, pygal charts and
  class-styled diagrams, draw in their colours instead of as black shapes.
  CSS variables are resolved, the `font` shorthand gives its weight, size
  and family, and shape positions and sizes (such as `x`, `cx`, `r`, `width`)
  and transforms (translate, rotate, scale) set from CSS are applied.
  Not applied: rules inside at-rules such as `@media`, or in a sheet for other
  media (`<style media="print">`); rules selected with
  the `~` combinator or a pseudo-class other than `:root`, `:first-child`,
  `:last-child`, `:only-child`, or `:not` of those (such as `:hover` or
  `:nth-child`); values
  using `calc()`; the `font-style` and `filter` properties; and SVGs too
  large to style quickly (over 1 MB, with very many rules and shapes, or
  with styles that would write out over 1 MB), which draw unstyled.

## [0.119.0+108] - 2026-11-18

### Added

- A video file an answer links in image syntax (`![caption](https://…/clip.mp4)`,
  also `.webm`, `.mov`, `.m4v` and `.m3u8`) shows as a 16:9 player the width
  of the message. Nothing loads until you press play. It expands into the same
  dialog images open in, and goes full screen from either, playing on from
  where it was. Its controls sit on one rail along the bottom: a progress bar,
  play, mute, time, expand and full screen, and for a streamed (HLS) video
  with renditions of more than one height a quality menu whose default, Auto,
  adapts to the connection (on Windows and Linux it plays the highest
  quality). A video that cannot be played offers to open it in
  the browser instead.
- **Library consumers:** a fork's web build must copy
  `web/vendor/shaka-player.compiled.js` into its own `web/vendor/`: the player
  loads it from there the first time a video plays, and without it no video
  plays on the web. See "Web video player" in `docs/authoring-a-flavor.md`.

### Changed

- `file_picker` moves to 13 and `package_info_plus` to 10, both onto `win32`
  6, which the video player's dependencies require.
- A pick that could not load a single item now reports a picker failure on
  Android and iOS. Android used to answer it with an empty pick.
- **Breaking:** **Library consumers:** the `pubspec.yaml` Flutter floor rises
  to 3.47.0, which `better_player` requires (`file_picker_darwin` 2.5.1, now
  a direct dependency, needs 3.41.0). Flutter 3.47 raises a macOS app's
  deployment target to 12.0 when it builds, so macOS 10.15 and 11 are no
  longer supported, and moves iOS and macOS plugins that ship a Swift package
  from CocoaPods to Swift Package Manager. The majors to check your own pins
  against are `file_picker` 13, `package_info_plus` 10 and `win32` 6, and
  `file_picker` 12 raised the iOS deployment target to 14.

### Fixed

- Images picked from the iOS photo library attach in the order they were
  picked. They used to arrive in whatever order they finished loading.
- An iOS build no longer links camera and location code it never calls, so
  App Store Connect stops asking for `NSCameraUsageDescription` and
  `NSLocationWhenInUseUsageDescription`. Under Flutter 3.47's Swift Package
  Manager, `file_picker` 11 linked all of DKImagePickerController, DKCamera
  included; `file_picker` 13's iOS picker has no such dependency.

## [0.118.0+107] - 2026-11-16

### Added

- Thread rows in the lobby's Threads tab and the room's thread sidebar show
  the thread's labels under its name, on one line: the first three as
  compact chips, then "+N". A screen reader hears one sentence naming every
  label.
- The Threads tab ends with a "No more threads" row, and "No threads yet"
  offers Refresh.
- **Library consumers:** `soliplex_design`'s `SoliplexChip.colored` takes
  `isCompact`, for a chip annotating a dense row.

### Changed

- CI builds and tests with Flutter 3.47.9. The `pubspec.yaml` floor stays at
  3.38.4, so consumers are unaffected.
- **Breaking:** **Library consumers:** `SoliplexApi.getAllThreads` requires
  `limit`. `ThreadPage` keeps an unmodifiable copy of its threads, and its
  constructor is no longer `const`.

### Fixed

- A Threads tab page that fails after the first keeps the loaded threads and
  offers an inline Retry for that page, instead of replacing the list with
  an error and starting again from page one. A first page too short to
  scroll loads the next one, and an empty cursor from the server ends the
  listing instead of paging the first page again.
- Saving a thread's Properties, in the lobby or the room, keeps labels the
  dialog did not touch, including ones the assistant added after the row
  loaded, and no longer sends back a deleted label. Properties opens from a
  fresh read of the thread, so a new thread's title is not blanked. A save
  that stores the name but not the labels says so, and a session lost in a
  room keeps the dialog open with the reason.
- An `@label` search typed while the server's labels are loading, or after
  they failed to load, no longer says the label doesn't exist: it waits, or
  offers Retry. Threads and labels errors are described in words, and a
  server refusing access offers no Retry.
- A label's colour is stored the same whichever theme picked it.
- Deleting a label someone else already deleted counts as done, and editing
  one drops its row with the reason.
- A thread whose labels can't be read is still listed, without them. A
  cross-room listing entry with no room fails the page with a logged reason,
  instead of showing a row that opens a dead route.
- With a screen reader on the web, the thread search keeps focus when its
  `@` menu opens. Label chips read as their names, the Properties dialog's
  labels are checkboxes that report whether the thread carries them, and
  colour swatches are radio buttons named for their colour.

- A thread started with New, or by attaching a file with no thread open, runs
  its first message on the run the server made with the thread rather than a
  second run, so the server's automatic labelling, which needs a thread to
  have one run, can now label it.
- A message that fails before any run holds it, such as a first message the
  server refuses on a new thread or one for which no run could be created,
  goes back to the composer instead of disappearing, and is kept through
  sign-in when the refusal was an expired session.
- **Library consumers:** `ThreadHistory.unusedInitialRunId` is the id of a
  thread's initial run while nothing has been sent on it. Seeded through
  `AgentRuntime.seedThreadHistory`, it is the run the thread's next
  `AgentRuntime.spawn` runs on, until a send on it succeeds.
  `AgUiLlmProvider.startRun` with an `existingRunId` now waits for the
  backend's first answer before returning: a refusal (a 4xx answer) throws,
  and any other failure before the answer arrives on the returned stream.
  When the backend refuses that run with a 400 and the thread, read again,
  no longer shows it unused, it creates a run and sends on it once.

## [0.117.0+106] - 2026-11-11

### Added

- The lobby splits into Rooms and Threads tabs. Threads lists every thread
  you have on the selected server, most recently active first, a page at a
  time, each row naming its room and when it was last active. One search box
  finds threads by name and, with `@label`, by label; `@no-label` finds the
  threads nobody has labelled. Signing out, or a session expiring, clears the
  list and offers Sign in; switching servers starts unfiltered. Opening a
  thread and coming back keeps the loaded pages, scroll position and search,
  and moves threads with newer activity to the top. A server older than
  soliplex 0.88 shows "Threads need a newer server".
- Thread labels (soliplex 0.92). Every thread has a Properties entry, in the
  lobby's thread menu and the room's thread sidebar, to attach and detach
  labels; the lobby menu also renames and deletes a thread without opening
  it. Labels show as quiet tinted chips. Server administrators get a Labels
  tab to create, rename, recolour and delete labels and see how many threads
  use each; a new label starts a neutral grey, which stays offered in the
  picker. The label editor warns that everyone on the server can see label
  names and that the assistant may apply labels on its own.
- **Library consumers:** `SoliplexApi.getAllThreads` pages a user's threads
  across every room as a `ThreadPage` (`threads`, `nextCursor`, `hasMore`),
  filtered by `labelIds`, `unlabeled` or `query`. `SoliplexApi.getLabels`,
  `createLabel`, `updateLabel` and `deleteLabel` manage the label catalogue,
  and `setThreadLabels` sets a thread's labels; `ThreadLabel` models one
  label, and `ThreadInfo.labels` carries a thread's labels. Code that
  implements `SoliplexApi` must add these methods.
- **Library consumers:** `soliplex_design` adds `SoliplexChip.colored` for a
  chip in a data-supplied colour, `swatchTint` to quiet a swatch,
  `neutralSwatch`, `hashedHueColor`, `hueColor` and `colorFromHex`.

## [0.116.2+105] - 2026-11-10

### Added

- The Members card adds login rules as well as people. Add access now offers
  People or Login rule; a rule is picked from the checks the server has
  registered, each with its description, and given the Reader or Member role.
  Rule rows show what their check does. A server older than the list of checks
  (soliplex 0.92) gets a note that rules are added with `soliplex-cli` there.
  A server with no checks registered says so, and a failed read of the
  checks offers Try again.
- **Library consumers:** `SoliplexApi.getLoginChecks` lists the checks a
  login rule can call, as `LoginCheck` (name and optional description), from
  `GET /v1/installation/jsonpath_functions`. Server administrators only.

## [0.116.1+104] - 2026-11-09

### Added

- Room info has a Members card for server administrators. It lists who can
  open the room: people by email or username, login rules, and entries set
  elsewhere, which it shows as stored and keeps on every save. Administrators
  add people as Reader or Member, change a role, and remove people and rules.
  Their own row is locked. The card reads nothing until opened, and reads the
  room again just before each save, which replaces the room's whole policy.
- A room without a policy shows as public, read-only, with the server command
  that makes it private. When the server cannot read a room's access, as a
  login rule naming a check it no longer has causes, the card gives the server
  commands that list and remove the entry, with the room filled in.
- **Library consumers:** `SoliplexApi.getRoomPolicy` reads a room's access
  policy (`null` when it has none) and `SoliplexApi.setRoomPolicy` replaces
  it whole; both are for server administrators. `RoomPolicy`, `AccessEntry`,
  `AccessSubject`, `AccessSubjectKind`, `AccessPermission` and `AccessEffect`
  model it. A policy holding a key, effect or permission the client does not
  know, or an entry without exactly one subject, throws
  `MalformedResponseException` rather than being dropped by the next save.

## [0.116.0+103] - 2026-11-06

### Added

- Every stored file in the file lists shows when it was last modified and its
  size, as `5m ago · 2.4 KB`, on a muted line under its name. Hovering over
  that line, or a long press on touch, shows the exact local time. When the
  server does not report one of them, the row shows the other alone; when it
  reports neither, the row shows only the name.
- A workspace folder shows, under its name, how many files lie below it and
  when the newest of them changed, as `6 files · 2d ago`.
- An upload in progress shows `Uploading` and the file's size under its
  name, so its row keeps its height when the upload lands on a server that
  reports times or sizes.

### Changed

- Files inside a `.git` or `__pycache__` folder, at any depth, and files
  named `.git` or `__pycache__`, are left out of the workspace: the files
  panel in every sort, folder counts, the files button's count, the
  workspace notice, and the preview's pages. A workspace holding only such
  files reads as empty.
- A workspace file the server no longer serves reads "File isn't available
  anymore" in the preview, rather than "File no longer exists": the server
  answers the same way when the whole workspace is not served.
- A file row's action buttons take taps across the row's full height.
- A time a minute or more ahead of the device's clock, as clock skew gives,
  shows its date rather than "Just now", in file lists, thread tiles and
  room cards alike.
- **Library consumers:** a negative `size_bytes` in a file listing is read
  as unknown (`sizeBytes` null) and logged as a warning, rather than kept.
- The files panel's sort bar stays at the top of the panel while the lists
  under it scroll.
- A workspace folder's icon lines up with the icons of the files at its level.
  Its open-and-close chevron moved to the right of the row, in line with the
  download buttons, pointing down while closed and up while open.
- Under Folders, every workspace folder opens and closes, not only the
  top-level ones. Each folder lists its own files, then its folders.
  Top-level folders start open and nested folders closed, and each stays as
  the reader left it across sorts. A chain of folders that each hold only one
  folder shows as one row, such as `raw/archive/2023`. Each level indents,
  four levels fully and each deeper level by a little, so a file always sits
  inside its folder's row; a folder deeper than four levels shows its
  parent's path after its name. Under Folders, a file's row does not show
  its directory, and its preview pages through the files of its own folder
  only. Show on the workspace notice opens every folder above the new
  files.
- A Collapse all folders button sits at the right of the files panel's sort
  bar, and closes every workspace folder at once. It shows when the
  workspace has folders, and is disabled, saying why, under Name, Modified
  and Size, or when no folder is open.
- Tapping a workspace file the app cannot preview opens the preview at that
  file, on its "Can't preview" page with a Download button, rather than
  downloading it. The row's download button downloads in one tap.
- The file preview has a download button beside Close on every page. It,
  the Download button of a page that cannot show the file, and the file's
  row show one download of the file, which stays with it while paging, when
  the list refreshes, and when you leave its room and come back: a file
  starts no second download while one runs or its save shows. A failed
  download says why, such as that the file isn't available anymore, the
  server could not be reached or is temporarily unavailable, the user must
  sign in again or has no access, or the save failed. The failure stays
  until the user taps to retry it, or until the downloads are cleared, as
  when its server is removed or another user signs in on it. A row's and
  the title bar's download buttons say why in their tooltip; the button of
  a page that cannot show the file reads "Retry download" with the reason
  under it. That button's tooltip says what it saves. Tapping a row's
  download button while it runs or its save shows does nothing. A download
  still fetching opens no save dialog once its server is removed, another
  user signs in on it, or its user signs out.
- The file preview's title shows the file's whole name and directory,
  wrapping onto as many lines as they need, after a `_`, `-`, `.` or `/`
  where it can, with no tooltip. A title taller than a third of the
  preview scrolls within that space.
- A file name cut short in a workspace or upload list shortens its middle,
  keeping its extension and the six characters before it, or its last six
  when it has no extension, or a long one: `output_2026…5_1432.csv`. A
  folder name cut short keeps its last six characters, with no extension
  split off (`experiment_r…_11_05`). A folder path cut short, a file's
  directory or a merged chain of folders, keeps its last folder whole
  (`project/s…/core/`), and cuts that folder's middle when it is too long
  alone.

### Fixed

- A screen reader announces a disabled sort option by its name before the
  reason it is disabled: "Size: None of these files has a size".
- A failure to save the file sort is logged with the sort being saved.
- A text message event for a message other than the one streaming is
  logged as a warning naming the event, its message id and the stream
  state, rather than dropped silently.

## [0.115.0+102] - 2026-11-05

### Added

- Every file list (the files panel's room uploads, thread uploads and
  workspace, and the room info screen's uploaded files) can be shown by
  Name, Modified, Size or Folders, from a bar at the top of the list.
  Tapping the active option reverses it. The choice applies to every list
  and is remembered across launches; Folders, A to Z is the default.
- Under Name, Modified and Size the workspace lists every file as a row of
  its own, showing its folder.
- Tooling output (`.git`, `__pycache__`) sorts last in every option and
  direction: after the other files of its folder under Folders, with the
  tooling folders after the other folders, and after every other file under
  Name, Modified and Size. Its file names are muted.
- Uploads still in progress or failed are listed first, ahead of the stored
  files, whatever the order.
- Modified and Size are disabled, and the list is shown by name, where no
  file has a time or a size, as with a server that does not report them.

### Changed

- An answer names the sources it cites by the numbers on their badges in its
  source list, "[2]", in place of the chunk id (a UUID) the model wrote.
  A source the answer's own list does not hold, shown in another answer's
  list, takes the number the backend gave it there; one the backend did not
  number is left as written. The numbers are text, not links. While an answer
  streams, an id no source list shows yet stays as written until the answer's
  sources arrive. A bracketed group holding any id without a number is left
  as written, as are ids inside code, a URL or math, and a group markdown
  reads as a link or an image. A group with an escaped bracket is not read as
  a citation: `\[a\]` usually shows as math, as it did before. The copy
  button copies an answer's text as written, chunk ids included, since the
  numbers name badges only beside the answer; text selected in the answer
  copies as it shows, numbers included.
- Inside a workspace folder, files sort by file name, ignoring case, rather
  than by full path, so files from different subfolders interleave. Root
  files and folders sort by name ignoring case.

### Fixed

- Events and thinking opened while the agent works stay open when its reply
  starts, and can be opened and closed while the reply streams.
- When reading, saving or removing a server's stored sign-in fails, the
  diagnostics log no longer shows the stored data the failure quoted,
  tokens included. The record keeps the platform's error code instead.
- A turn whose last assistant text is the empty message a tool call is named
  by shows its sources under its last shown answer. They were given to that
  empty message, which the timeline does not show.
- A sent question stays pinned at the top of the timeline while its reply
  streams below it. The reply streamed out of sight when the question was
  sent from about a screen or more above the end, when the theme switched
  between light and dark or the window moved to another display mid-reply,
  and on the web with the accessibility tree on.
- A reply that goes on to call a tool no longer flashes an empty "This
  message has no text" tile above the loading tile before the call starts.
  The loading tile keeps its animation when a tile above it comes or goes.

## [0.114.0+101] - 2026-10-30

### Added

- A user with a room's write permission can delete a room upload: a delete
  button on each stored file in the file panel's Room section and on the
  room info screen's uploaded files. It goes to the same users as the upload
  controls: when the server does not return the permission, to
  administrators only. It asks first, naming the file and saying it is
  deleted for everyone in the room, and shows a spinner while the delete is
  under way. When the delete fails, the file stays listed and a failed row
  naming it, at the end of the list, says why, with a dismiss button. Thread
  uploads have no delete.
- **Library consumers:** `SoliplexApi.deleteRoomUpload` deletes one file
  from a room's uploads. It throws `ArgumentError` for an empty argument or
  for a filename that is not one path segment (one holding `/`, or `.` or
  `..`), which would address another path.
- Hovering the room title, or long-pressing it, shows the full room name
  and server address, which a narrow header cuts short.
- **Library consumers:** `FileUpload.modifiedAt`, `FileUpload.sizeBytes`,
  `WorkdirFile.modifiedAt` and `WorkdirFile.sizeBytes` carry each listed
  file's last-modified time (UTC) and size in bytes, null when the backend
  omits a value or sends one of the wrong type or format; the file stays
  listed.

### Changed

- The room header's files button shows how many files the room, the thread
  and its workspace hold: "3 files" beside a folder in the brand's primary
  color, or the count on the folder where the header is narrower than a
  tablet, which a wide window's sidebars can make it. The count appears once
  every list has loaded. While the file panel is open the folder shows open
  on a shaded button.
- On the room info screen a failed upload's reason sits below its name, as
  in the file panel.
- A stored upload's row, in the file panel and on the room info screen,
  leads with the icon for its file type rather than a check.
- The entries of the file panel (room and thread uploads, Workspace files
  and folders) and of the room info screen's uploaded files are one
  height, with or without buttons, and every failed upload is one height.
  Their buttons, an upload's cancel and dismiss included, are drawn at one
  size in one column, and a failed upload's icons line up with the rows
  around it.
- An upload's progress ring spins once every byte is sent, while the
  server answers and the list catches up, rather than standing full as if
  done. It and a delete's spinner are drawn muted, about the size of the
  icons beside them. A screen reader hears an upload's ring as Uploading,
  with how far it has got while that is known.
- While a Workspace file downloads, its row's download button gives way to
  a spinning ring, named Downloading to a screen reader, where it looked
  ready and ignored taps, and the preview's download button shows it is
  loading, where it only greyed out.
- Once an upload's file is sent, its row no longer offers Cancel: the
  server can keep a file whose upload is stopped then, so Cancel said
  "Upload cancelled." for a file that still arrived. An empty file keeps
  Cancel while it waits its turn.
- A file's or folder's name, and a Workspace file's directory, in the file
  panel and on the room info screen can no longer be selected, on any
  platform. Hovering over a name or, on touch, a long press shows the full
  name, for uploads and Workspace folders as for Workspace files. A failed
  upload's reason can still be selected.
- **Library consumers (breaking):** `WorkdirFile.filename` is the file's
  path relative to the workspace root and can contain `/` (`dir/file.txt`);
  `WorkdirFile.basename` and `WorkdirFile.directory` split it.
  `SoliplexApi.getThreadWorkdirFile` takes such a path and throws
  `ArgumentError` for one with an empty, `.` or `..` segment, which would
  otherwise request a different path.
- **Library consumers:** `Room.userHasWrite` carries the rooms API's
  `user_has_write`: whether the signed-in user holds the room's write
  permission, or `null` when the server does not report it.

### Fixed

- The file panel's buttons, and the copy and dismiss on a message's
  send-error banner, show their hover, focus and press highlights, which
  their background had covered.
- A button that is loading keeps its label for a screen reader, which
  heard an unnamed button while the spinner showed, and a button with an
  icon keeps its width, which its smaller spinner narrowed.
- When the session expires or the user signs out, an upload still sending
  its file or waiting its turn fails, with "Session expired. Please sign in
  again." or "Upload stopped: signed out.", and can be dismissed; it stayed
  pending, with nothing left to end it. One whose file is already sent is
  left to the server's answer, and fails in the same words if the server
  refuses it.
- A cancelled upload whose row is dismissed before the server finishes
  storing it anyway shows in the list once stored; it stayed missing until
  the list next loaded.
- A screen reader names the room's menu button and the dismiss on its
  send-error, context-warning and reconnect banners and its upload and
  workspace notices, which it read as unnamed buttons.
- Tab and Shift+Tab move from control to control in the room and on the
  connect screen. Each press outside the message box (or the server address
  field) pulled focus into that field first, so traversal skipped controls,
  left the page or stopped at the button beside the field.
- A button showing a spinner stays a button to a screen reader on the web,
  which announced it as a loading spinner: a loading button, the room's
  files button while a list loads or an upload is under way, and the
  Workspace retry while it retries.
- A screen reader names the copy buttons, a citation's preview button and
  the thumbs up and down once each, where it read each name twice.
- Dismissing a failed upload's row takes it out of the failure notice, which
  went on counting it.
- A user with a room's write permission who is not an administrator gets the
  room info screen's upload controls; before, only administrators did. A
  user without it reads "You can't add files to this room." When the server
  does not return the permission, the controls go to administrators only; a
  user the administrator check says is not one reads "The server did not
  return whether you can write to this room.", and when that check fails,
  "Couldn't check whether you can add files here." with a retry.

- Files the agent writes into subdirectories of a thread's sandbox
  workspace (`dir/file.png`, `dir/sub/file.py`) appear in the Workspace file
  list. The files at the workspace root come first, then one row per
  first-level folder, its file count beside its name, that opens and closes the
  folder's files. A first-level folder named `.git` or `__pycache__` starts
  closed and is listed after the others. Each folder stays as the reader
  left it in that thread until they leave the room. Each file is named by
  its file name, followed in muted text by its directory below its folder,
  ending in `/`. When the row is narrow the directory is cut first, and
  hidden once the name fills the row; the tooltip holds the full path. The
  preview pages through the files of the tapped file's group, and titles a
  file by its name, with its directory, ending in `/`, on the line below,
  after the position when there are several files. The title's tooltip
  holds the full path. The workspace notice names an added file by its
  name, and leaves out files under a `.git` or `__pycache__` directory at
  any depth; its Show opens the folders that hold the files it names.
  Nested files preview and download like top-level files, and a download
  is saved under the file's own name. The listing skips an entry with an
  empty, `.` or `..` segment, or a NUL byte.
- A screen reader reads a Workspace file's name once, as its full path,
  rather than twice, or as a shortened name followed by the full name, and
  a folder by its name, its file count, and whether it is open.
- A file name too long for its Workspace row or the preview title is
  shortened before its extension at any system text size or bold-text
  setting, so a short extension stays visible unless the slot is narrower
  than the extension itself.
- A shortened Workspace file name keeps a gap before its preview button,
  as it does before a download button.
- The warning for a skipped upload or workspace entry names its room, and
  its thread for a thread's listing. An entry skipped for its URL, or for a
  workspace path with an empty, `.` or `..` segment, is also named by its
  file name, and a malformed URL is reported with the URL and the reason.
- A workspace download that fails to fetch logs the status code and the
  server's reason, as a preview does; one that fails to save logs the
  platform's error, with the local path when writing the file failed.

## [0.113.0+100] - 2026-10-26

### Added

- Every run but a thread's first names, as its parent, the run whose
  conversation it extends, which the backend records (v0.86 or later): a
  run resumed after a client tool names the run that waited, and a new user
  turn names the last run started on the history it sends. **Library
  consumers:** `SoliplexApi.createRun` takes `parentRunId`, sent as the
  backend's `parent_run_id`, and `Transcript.lastRunId` holds the last run
  started on a transcript.

### Changed

- **Library consumers (breaking):** `AgentLlmProvider.startRun` takes
  `parentRunId`, the run whose conversation the input extends. An
  implementation that runs in-process ignores it.
- A reopened thread joins a run to the turn before it only when the run
  names that run as its parent, its input ends with a tool message, and that
  run finished with a call still pending; a repeated user message no longer
  joins them. A run that repeats a user message without answering a tool is
  logged as an error.

### Removed

- **Library consumers (breaking):** `RunEventBundle.continuesTurn`. A reader
  that needs whether a replayed run continues a turn passes a
  `RunFoldObserver` to `getThreadHistory` and reads `runStarted`'s
  `continuesTurn`.

### Fixed

- The diagnostics screen shows a stream the server refused (a run answered
  with 403, say) as an error with its status code, response headers and
  error body, instead of as a green "complete" with no content. **Library
  consumers:** `HttpStreamEndEvent` carries `statusCode`, `reasonPhrase`
  and redacted `headers`; its `isRefused` says the status was not 2xx, and
  its `isSuccess` is false when it was refused.
- A refused stream says why: when the server gives a reason, the run's error
  shows it in place of "HTTP 403: Forbidden", and a
  `soliplex_client.http_transport` warning records the status, path,
  content type, `Server` header, bytes read (up to 4 KB), how the read of
  the error body ended, and that reason. Cancelling while the error body is read still
  cancels the run. The warning records only the content type and bytes read
  of a body that is not JSON, such as a proxy's HTML page. **Library
  consumers:** `HttpTransport.requestStream` reads a refused stream's body
  for up to 2 seconds before throwing, and the exception carries the
  reason as `serverMessage`.
- A server's reason for an error, on any request, is the first non-blank
  string among its JSON `message`, `error` and `detail`, with JWTs and
  `Bearer`/`Basic` values of 16 or more characters replaced by
  `[REDACTED]`, and capped at 200 characters plus an ellipsis. A blank
  reason no longer replaces the status, and a field of another type no
  longer hides the reason in a later one.

## [0.112.0+99] - 2026-10-22

### Added

- A **Preferences** page, first in every ⋮ menu (the connect screen, the
  lobby sidebar and the room rail), with one setting per device: **Low
  bandwidth mode**, off by default. On, it asks each server for whole messages
  instead of streamed text, by naming the server's `message` SSE delivery
  profile; off, it asks for nothing and the server's own default applies. The
  page lists the servers that offer no such profile and those that could not
  be checked. It opens before sign-in. The connect screen's ⋮ tooltip now reads
  "More".
- **Library consumers:** `ForwardedPropsResolver`, taken by `AgentRuntime`
  and `RunOrchestrator`, supplies a turn's `forwardedProps`. It is read once
  when the turn opens, and every run of the turn sends that value, including
  one resumed after a client tool. `SoliplexApi.getSseDeliveryProfiles()`
  returns the installation's named delivery profiles.
- **Library consumers:** following a run still going on the backend.
  `ThreadHistory.runInProgress` reports the thread's newest run, when the
  backend has not finished it and a client can follow it, with the user
  message that started it, as a `RunInProgress`. `AgentRuntime.follow` follows it in a new session that
  renders and ends as a run from `spawn` does, without creating a run, built
  on `AgentSession.follow`, `RunOrchestrator.followToCompletion` and
  `AgUiStreamClient.followRun`. `AgentLlmProvider` gains `followRun`; an
  implementation that runs in-process throws `UnsupportedError` from it.
- **Library consumers:** a `RunFoldObserver` is told each step of folding a
  run: each run starting, each event folded with the `RunFold` after it, and
  how each run ended, as a `RunEnding` (completed, waiting on a client tool,
  failed or cancelled). For the same events, a live run and a replayed one
  report the same calls in the same order, except a client-tool wait that
  ended without resuming the turn, which only live sees.
  `SoliplexApi.getThreadHistory` takes one for the runs its replay folds, and
  tells it how each run ended once the next run whose events were read
  starts, or the history ends. `RunOrchestrator.runToCompletion` and
  `followToCompletion` take one for the runs they fold, and
  `AgentSession.observeRunFold` attaches one to a session's runs, one at a
  time, for a `SessionExtension` to call from `onAttach`. An observer that
  throws stops neither a live run nor a replay: both tell it through a
  `GuardedRunFoldObserver`, which logs its first failure at each step once
  (once a turn live, once a load on reload), hands it to the zone too where
  asserts are checked, and goes on telling it every step.

### Changed

- **Library consumers (breaking):** `processEvent`'s `undatedEventTime:` is
  renamed `createdAt:` and is required. It is the time a message the event
  mints is dated at; `processEvent` no longer dates a message from the event's
  own `timestamp`, so a caller resolves it.
- The Docker builder moves from Ubuntu 20.04 to 24.04 (noble), and the builder
  and nginx base images are pinned by digest.

### Removed

- **Library consumers (breaking):** `AgentSession.conversationActivities` and
  the top-level `conversationActivitiesOf`. A reader of a session's
  activities switches on `session.runState` and reads the `conversation`
  the state carries, or attaches a `RunFoldObserver` with
  `AgentSession.observeRunFold` and reads `fold.conversation.activities`.
- **Library consumers:** `RunEventBundle.events`. A reader that needs a run's
  events as replay folded them passes a `RunFoldObserver` to
  `getThreadHistory`.

### Fixed

- Leaving a room while a new thread's first reply is starting no longer loses
  the reply.
- **Library consumers:** `AgUiLlmProvider.startRun` sends the `forwardedProps`
  the run input carries; it dropped them.
- A reply with an event whose timestamp no date can hold no longer shows as
  failed with "Some of this run's events could not be read"; the event is read
  without its time.
- A client tool's step shows once in the work above a reply, instead of a
  second time when the client runs the tool.

- A thread opened while a reply is still being written shows it and follows
  it to the end: after a page reload or an app restart, or on another device.
  It used to show neither the reply nor the message that asked for it, and the
  next message sent left that turn out of what the model was sent. The reply can be stopped as one sent from the thread can. If
  the backend lost the run (it restarted mid-run), the reply stops being
  followed after 10 minutes with no new output, and shows as cut off.

- A citation that merged passages from several sections shows the cited
  section's own heading path, instead of chaining every section's heading as
  if each were nested in the one before. A merged citation recorded without
  its chunk's heading path shows none.
- A citation's heading path no longer ends in, or holds, an empty level
  ("Architecture > ") when it carries an empty heading.
- **Library consumers:** `SourceReference.headings` is the cited chunk's
  heading path. For a citation that merged several chunks it was every merged
  chunk's headings in one list; it is now the cited chunk's path, and empty
  when the citation does not report it. Empty headings are dropped.

## [0.111.1+98] - 2026-10-15

### Added

- **Library consumers:** `isRetryable(error)`, whether sending the same
  request again may succeed: a transport failure or a 5xx error. It is the
  rule the AG-UI stream already used to decide whether to resume.

### Changed

- Android release builds are signed with the app's release key, read from
  `android/key.properties`, instead of the debug key, and fail when that file
  is missing. See `docs/developer-setup.md`.

### Fixed

- Switching a citation's chunk view back to a view already loaded shows its
  pages at once, without a loading spinner in between.
- The chunk view offers Retry only for a failure retrying can fix. When the
  backend has no page images to draw, it says so instead of reporting a
  failure, and in the chunk-only view suggests "Show context the answer used".

## [0.111.0+97] - 2026-10-14

### Added

- **Library consumers:** `SourceReference.chunkDocItemRefs` and
  `SourceReference.chunkPageNumbers`, the doc-item refs and pages of the cited
  chunk itself, read from the citation's `chunk_meta`. Empty when the citation
  does not report them. The `Citation` that `RagSnapshot.resolveCitation`
  returns carries them as `Citation.chunkMeta`.

### Changed

- A citation's chunk view highlights only the matched chunk, and no longer
  sends the citation's doc-item refs to the backend when it opens. A "Show
  context the answer used" switch above the pages restores the highlight of
  the passage the citation quotes, sending the refs for that citation only
  once it is turned on. When the citation quotes nothing beyond the matched
  chunk, the view says so in place of the switch.

## [0.110.0+96] - 2026-10-13

### Added

- **Library consumers:** `RunFold`, which folds one AG-UI run into a
  `Conversation` event by event, as both a live run and a reopened thread do.
- Each release publishes its web build as a container image,
  `ghcr.io/soliplex/frontend-web`, tagged by version (`0.110.0`, `0.110.0-96`,
  `0.110`, `latest`), for downstream images to copy from.
- The Docker web build moves its assets under a per-release directory when
  given a `RELEASE_HASH` build argument, so browsers fetch the new client after
  an upgrade instead of a cached one. It bundles CanvasKit rather than loading
  it from Google's CDN.

### Changed

- Files the assistant writes to a thread's workspace are listed in the room
  header's files panel (under the folder button) in a Workspace section, for
  the whole thread, instead of under each reply. When a run adds files to
  the open thread's workspace, a notice above the input says "Added … to the
  workspace", with Show to open the panel. Needs soliplex 0.84 or later;
  older servers show no workspace files.
- **Library consumers (breaking):** `SoliplexApi.getRunWorkdirFiles` and
  `getRunWorkdirFile` are replaced by `getThreadWorkdirFiles(roomId,
  threadId)` and `getThreadWorkdirFile(roomId, threadId, filename)`, matching
  the backend's per-thread workspace.
- A failed run that still has a reply shows its outcome below the reply as a
  muted notice with "View or add a note" and the time, instead of a red error
  row. With no error text it says "Run failed, no reason given". The red
  banner above the input still appears when a run fails live.
- Every failed run's notice has a copy button for its error text.
- A thread whose last seen message was such a red error row shows no "New
  messages" divider the first time it is opened after updating.
- **Library consumers (breaking):** `FailureReason` has a new value,
  `streamEndedEarly`, for a run's stream that ends with no error and no
  terminal event (previously reported as `networkLost`).
- **Library consumers (breaking):** `processEvent`'s `runCreated:` is renamed
  `undatedEventTime:`.
- **Library consumers (breaking):** `RunEventBundle` requires
  `continuesTurn`.
- **Library consumers (breaking):** `ThreadHistory.runs` holds no bundle for a
  run that could not be fetched.
- **Library consumers (breaking):** `ThreadHistory.runOutcomes` has no entry
  for a run that waited on a client tool and was resumed.
- **Library consumers (breaking):** `ToolCallMessage.fromExecuted` takes no
  `id`; it requires `runId`, which names the message, and `createdAt`.
- **Library consumers (breaking):** `TextMessage.fromParts` keeps `parts` only
  when they carry an attachment, so `parts` is null for text alone.

### Fixed

- A reopened thread keeps the partial reply of a run that was cut off, as it
  showed while the run was streaming, instead of dropping it.
- A reopened thread dates a run's rows that carry no time of their own (a
  reply, the run's end or failure, an event that could not be read, a cut-off
  notice) at the time of the run's last event that carried one, instead of
  the run's start, which sorted them above the reply they follow.
- A reopened thread shows a turn that ran a client tool as it showed live:
  the tool's card with its result, and the turn's work above its reply,
  instead of a "no response" tile holding that work.
- A thread opened while a client tool runs shows the turn at once, and keeps
  it as the session ends it: no "no response" tile for the run that waited on
  the tool, and the tool's result stays even when the history arrives late.
- A client tool that fails is reported to the model as a failed tool call,
  not as a result that succeeded, and shows as failed after a reload.
- A client tool's card is dated at the last event of the run that called the
  tool that carried a time, as after a reload, instead of the device clock.
- A reply, a run's end or failure, or an event that could not be read, that
  arrives without a time of its own shows the time of the run's last event
  while the run is live, as it does after a reload, instead of no time.
- A run cut off after one of its events could not be read says "Some of this
  run's events could not be read" while live, as it does after a reload,
  instead of "Stream ended without terminal event".
- A run that fails with an empty error message is reported as a failed run,
  and filed like any failure the backend reports, instead of as a stream that
  ended early beside an event that could not be read.
- A failure with no error text says "The run failed without giving a reason."
  instead of showing a blank banner.
- **Library consumers:** a `RunOrchestrator` disposed mid-run hands back the
  conversation a stop leaves (the partial reply kept, what the run was sent
  restored) instead of the running one.
- **Library consumers:** a `RunOrchestrator.reset()` while a client tool runs
  no longer starts the run that would resume the turn on the backend.

### Removed

- **Library consumers (breaking):** `runErrorMessageId` is no longer exported
  from `soliplex_client` or `soliplex_agent`.

## [0.109.0+95] - 2026-10-08

### Added

- A ring beside the send button shows how full the model's context window
  is: the backend's count for the thread's newest measured run, plus an
  estimate of what came after it and of the draft. Its tooltip and
  screen-reader label mark an estimate (`~54%`) and say `>100%` once the
  thread is past its window. The ring stays hollow until a run has measured
  the thread, or when the room's model declares no window.
- A banner over the timeline warns once the reading passes 80% (85% from a
  128k window), saying whether the conversation or only the message being
  written is too big. Dismissing it hides it until the reading gets worse or
  the next send; leaving the thread clears it.
- The stdout log sink prints a record's attributes.
- **Library consumers:** in `soliplex_client`: `Transcript`, `MeasuredRun`,
  `RunUsage`, `SoliplexApi.getRunUsage`, `RoomAgent.contextWindow`,
  `ThreadHistory.transcript`, `ThreadHistory.latestMeasurement` and
  `appendToolResult`. In `soliplex_agent`: `ContextUsage`, `ContextLevel`,
  `estimateTranscriptTokens`, `estimateMessageTokens` and
  `estimateDraftTokens`. In `soliplex_design`: `warningContainer` and
  `onWarningContainer` on `SymbolicColors`.

### Changed

- Each run sends the thread's whole history (tool calls, their results and
  activities), not only user and assistant text. The model now remembers what
  its tools returned, and a skill that was loaded stays loaded on the next
  turn. Once this version has sent on a haiku.rag thread, an older frontend's
  send on that thread is refused; this version recovers it.
- After Stop, the next send carries only the stopped question, not what the
  run streamed, so "continue" restarts rather than resumes. After a reload it
  carries the whole run.
- **Library consumers (breaking):** a run sends `ThreadHistory.transcript`,
  not `ThreadHistory.messages`. A `ThreadHistory` built by hand and passed to
  `seedThreadHistory` sends no history.

### Removed

- **Library consumers (breaking):** `convertToAgui` is no longer exported
  from `soliplex_client` or `soliplex_agent`.

### Fixed

- A haiku.rag thread whose question was stopped, or ended with an error,
  after a search can be sent to again; haiku.rag used to refuse it because it
  had no record of what the run cited.
- The composer keeps its text field across thread and room switches.

## [0.108.0+94] - 2026-10-02

### Added

- The banner also says when some sources for earlier answers couldn't be
  shown: a stored `citation_index` entry that is not an object or does not
  parse, or a `rag` `citation_index` that is not a map. An answer citing a
  skipped entry shows fewer sources than it cited.
- **Library consumers:** `ThreadStateWarning.sourcesSkipped`,
  `RagSnapshot.carriesUnreadableCitations` and
  `RagSnapshot.withUnreadableCitationsDropped`.
- **Library consumers:** `CallbackParams`, the type of `standardFlavor`'s
  `callbackParams`, is exported.

### Changed

- The schema drift test checks haiku.rag 0.89.0, the version `afsoc-rag`
  deploys and backend `main` pins; the 0.84.0 and 0.87.0 snapshots are gone.
  Threads stored by 0.84.0 still read as before.
- The signed-in user's identity on a server comes from the ID token, and from
  the access token only when there is none or it can't be read. On Keycloak
  both carry the same identity, so drafts, read markers and thread positions
  stay where they are.
- The account name and email come from the sign-in tokens instead of a
  `/api/user_info` request, so they show as soon as the app opens. The lobby
  and the room rail show the email once when it is also the name or username.
- After a web sign-in, the tokens leave the address bar before the app starts
  loading rather than once it has booted. Forks with their own
  `web/index.html` need the script in `docs/authoring-a-flavor.md`; without it
  sign-in still works and the app logs an error.
- An auto-connect address (`?url=`, from the app's own sign-in prompts or an
  iOS deep link) connects only to a server already in the app's list, at the
  address it was added with; any other address is ignored.
- **Library consumers:** `AuthProviderConfig.scope` is `String?`.
- **Library consumers:** `buildRouter` starts at the config's initial route
  when the platform's start address can't be decoded.

### Removed

- Handling for the `THINKING_*` and `MESSAGES_SNAPSHOT` events, and the
  bridging of `STEP_STARTED`, none of which a supported backend emits live:
  they now pass through unprocessed. Reasoning an older backend stored as
  `THINKING_*` events no longer shows when such a thread is reopened, and a
  `MESSAGES_SNAPSHOT` no longer logs a warning.
- Web sign-in against backends that return the tokens in the query string
  (before `v0.82.2` / `v0.83.2`); those put the tokens in the logs of the
  server hosting the app.
- **Library consumers (breaking):** `StepProgress` removed from
  `ExecutionEvent`; `bridgeBaseEvent` maps `STEP_STARTED` and every
  `THINKING_*` event to `null`, and `processEvent` leaves the conversation and
  streaming state unchanged for every `THINKING_*` event.
- **Library consumers (breaking):** `UserProfile`, `LobbyState.userProfiles`,
  `ServerSidebar.profiles`, `RoomAccount`, `RoomRail.account` and
  `accountFromJson` removed; use `accountFromClaims` and
  `AuthSession.currentUserClaims`. `signedInLabel` moved from `room_rail.dart`
  to `user_claims.dart`.

### Fixed

- A user whose identity provider has no first or last name on file no longer
  shows as `<unknown> <unknown>`; the account falls back to their username or
  email.
- Connecting to a backend whose sign-in provider has no configured scope no
  longer fails while reading its providers.
- A server whose session has expired can now be logged out of from the
  lobby. Logging out of it, or removing it from the lobby or the home screen,
  also ends the identity provider's session, so adding it again asks for
  credentials instead of signing straight back in. If that sign-out fails, the
  server stays, with options to try again or remove it anyway.
- On web, signing out of a server or removing it now saves the change before
  the browser leaves for the identity provider.
- A failed sign-out now says what went wrong in a plain sentence. It no longer
  shows or logs the text the sign-in library returned, which on iPhone, iPad or
  Mac could include the session's ID token.
- On the home screen, a server signed out in the background (for example
  after inactivity) now shows its remove button and moves to the signed-out
  group straight away.
- A thread whose stored `citation_index` holds an entry the app cannot read
  (not an object, or missing or mistyping a required field), or whose `rag`
  `citation_index` is null or not a map, can be sent to again. haiku.rag
  rejected the whole run on those, and the failed run's final snapshot echoed
  them back; a send now drops them, and the app could not show them either.
  A dropped entry is logged by namespace and count. After a drop, a new
  citation can repeat an existing badge number. An entry whose optional field
  has the wrong type is still sent and still rejected.
- The thread-state banner no longer squeezes the conversation out of view on
  a short screen: it takes at most a third of the height and its lines
  scroll.
- Opening a thread saved by haiku.rag 0.33 to 0.40 no longer floods the
  diagnostics log: the whole citations its `rag` state holds are logged once
  per state, with a count, not once each. The stored-state warnings are
  judged on each run's final state, the one its answer's sources come from,
  so an entry a run repaired before it ended no longer warns.
- Sending from, or dismissing the banner of, a thread view that has just been
  closed no longer throws.
- A failed history refresh over loaded messages is recorded in the
  diagnostics log, by thread and type of failure.
- A web sign-in link whose query can't be decoded shows an error instead of
  stopping the app from starting.
- Opening the web app at an address it can't decode (such as `%FF` in a
  room link) opens the app's start page instead of leaving the splash screen
  up.
- A storage failure while starting a sign-in shows an error instead of
  leaving the spinner up.
- A re-sign-in's return page applies only to the server it was issued for,
  and one that can't be decoded is dropped.
- A sign-in completes even when the saved sign-in state can't be cleared
  afterwards.
- Prose with a bracket followed by a space, such as `( Note 2&5 )`, renders
  as text instead of a LaTeX parser error. Math is recognised only between
  `$…$`, `\(…\)`, `$$…$$` and `\[…\]`; `\ce{…}` and `\pu{…}` are no longer
  treated as math.

## [0.107.0+93] - 2026-09-29

### Added

- A test checks the RAG state the frontend reads against schema snapshots of
  the two supported haiku.rag versions: 0.84.0, which `afsoc-rag` deploys, and
  0.87.0, which backend `main` pins. It fails when a snapshot has a field or
  type the frontend neither reads nor lists as unread, when a field the
  frontend reads changes type or is missing from either version, when a field
  it writes on send changes type, when `Citation`'s required fields stop
  matching its parser, or when a supported snapshot is missing or has no `rag`
  namespace. The snapshots are refreshed by hand with
  `tool/refresh_agui_feature_schemas.dart`, which refuses a backend checkout
  with uncommitted changes or untracked files; see
  `docs/refreshing-backend-schema-snapshots.md`.
- A banner above the composer says when a thread's stored state cannot be
  fully used. Its first reason: a thread saved by haiku.rag 0.33 to 0.40, whose
  earlier answers show no sources. Dismissing it keeps it hidden across history
  refreshes; a send whose state still carries the reason brings it back, and
  reopening the thread shows it again.
- **Library consumers:** `ThreadStateWarning`, `ThreadHistory.storedStateWarnings`,
  `threadStateWarnings`, `outgoingStateWarnings`, `citationStateWarnings` and
  `RagSnapshot.carriesNonIdCitations`.
- The banner also says when a thread's saved document or database selection
  cannot be read back — a `rag` `document_filter` that is not a string, or a
  non-empty one with no document id in it, or `sources` that is not a list of
  names — so answers from now on may search more than earlier answers did. It
  is judged on the newest run's input; a send brings it back only while the
  thread's loaded history is still what the send starts from.
- **Library consumers:** `ThreadStateWarning.scopeUnreadable`.
- The banner also says when some of a thread's earlier results couldn't be
  restored: a state delta that could not be fully applied, with no later
  snapshot to replace the state. Threads written before the backend closed
  every run with a snapshot are where this is expected; a run whose stream
  breaks off after such a delta also raises it. Once a later run's snapshot
  replaces the state, reopening the thread no longer shows it.
- **Library consumers:** `ThreadStateWarning.stateIncomplete`,
  `Conversation.aguiStateIncomplete` and `ThreadHistory.aguiStateIncomplete`.

### Changed

- **Library consumers:** `RagSnapshot.withEmptyRunScopedKeys` and
  `RagSnapshot.extractAll` also treat a `rag` block that carries `citations`
  without a `citation_index` as citation-bearing: the first empties its
  `citations`, `searches` and `executions`, and the second reads it as citing
  nothing. Blocks in other namespaces still need a `citation_index`.
- **Library consumers (breaking):** `applyJsonPatch` returns a
  `JsonPatchResult`, the patched `state` and whether no operation was skipped
  (`complete`), instead of the patched map. Read `.state` for the map. A
  skipped operation, including any `move`, `copy` or `test`, makes it
  incomplete.

### Removed

- **Library consumers:** `SourceReference.chunkIds`, which nothing rendered.
  Passing `chunkIds:` to `SourceReference` no longer compiles, and equality and
  `hashCode` no longer consider it.
- **Library consumers:** `Citation.chunkIds` and `Citation.toJson`, which
  nothing read. They were reachable through the `Citation` that
  `RagSnapshot.resolveCitation` returns; code using either no longer compiles.
- **Library consumers:** `SoliplexApi.getMontySchemas`, which called a route
  no supported backend serves. Code calling it no longer compiles.

### Fixed

- The diagnostics log no longer records the text of a RAG search when one of
  its results is malformed; the warning names the search by its position.
- A malformed document or room-stats entry the app skips is now recorded in
  the diagnostics log, by its id and the type of failure; a room-stats response
  in which every entry is malformed is recorded as an error. Before, these
  reached only a debugger.
- A thread last saved by haiku.rag 0.33 to 0.40 can be sent to again in a
  room without evidence compaction. Its stored `citations` held whole citation
  objects, which every supported backend rejects; a send now empties them, as
  it already did for current threads. In a room with evidence compaction and an
  earlier search, the backend still refuses such a thread.
- A thread whose saved `document_filter` is not a string, or whose `sources`
  is not a list of names, can be sent to again. Every supported backend
  rejects such a value, and a send that did not overwrite it (a room with no
  database choice, or a flavor with the document filter off) carried it out
  unchanged on every retry; a send now clears it, to no document filter and
  every database.
- **Library consumers:** `withRejectedScopeCleared`.
- A state delta operation the app skips is logged without its value or full
  path, at most by its namespace and path depth, and so is one citation
  extraction skips: a path can carry a search query. A delta that leaves the
  state incomplete is also recorded with its thread and run ids, and an
  activity patch with its message id.
- A state delta whose path escapes `/` or `~` in a key (as `~1` and `~0`, for
  a search query with a slash), or names the key `""` with an empty segment,
  lands under the key it names.

## [0.106.2+92] - 2026-09-28

### Changed

- A thread's database selection is fixed by its first message, so every turn
  searches the same databases. Afterwards the chips stay on screen, disabled,
  as the record of what the thread searches; they are also disabled while the
  thread's history is loading. A thread not yet created stays editable until
  its first send.

## [0.106.1+91] - 2026-09-24

### Added

- A room whose RAG skill searches more than one database shows them as chips
  above the composer, with a "Searching N of M databases" line. A thread's
  selection narrows what the agent searches, is remembered per thread, and is
  restored from the thread's history. The chips are disabled while a run is in
  progress, the last selected database cannot be deselected, and selecting
  every one returns to the default. A database the backend reports as missing
  is never offered or sent. Each RAG namespace is sent only the databases it
  searches. A single-database room shows no selector, and clears a narrowing
  left from when it offered a choice.
- An answer's citations are grouped under a heading per database they came
  from, with unattributed ones last under "Other sources"; no headings appear
  when no citation names a database. A long database name stays on one line,
  with the full name in a tooltip. Opening a cited chunk asks the database it
  came from, since chunk ids repeat between copies of a database.
- **Library consumers:** `RagDatabaseScope` reads a room's database names per
  RAG namespace from its skills. `buildRagSourcesOverlay` and `ragSourcesKey`
  compose the `sources` state a run sends. `ThreadHistory.databaseSources`
  carries a thread's latest selection; `SourceReference.database` and the
  `rag` schema's `Citation.source` name a citation's database, and
  `SourceReference` equality now includes it.
  `SoliplexApi.getChunkVisualization` takes an optional `database:`.
- **Library consumers:** `SoliplexChip.filter` accepts a null `onSelected`,
  rendering the chip disabled.

## [0.106.0+90] - 2026-09-23

### Added

- **Library consumers:** `ChatMessage.runId` names the run that produced a
  message. It is stamped where messages are minted — a committed or partial
  reply, a run's outcome and error rows, the user message a run was started
  with, a client tool's result — and on the optimistic user echo once its run
  starts. It stays null only where no run produced the message, such as an
  error that arrived before any run began. `DroppedEventMessage.runId` is now
  that same field.
- **Library consumers:** `TextMessage.namedByToolCall` records that a tool call
  named the message as its parent, and `existsOnlyForToolCall` asks whether an
  assistant message exists for nothing else — named by a call, with no text but
  whitespace.

### Changed

- **Breaking:** how a run ended is recorded, not rendered, at the moment it
  ends. Every run that ends parks its outcome in `Conversation.runOutcomes`,
  keyed by run id and carried through `ThreadHistory.runOutcomes`, and the room
  timeline decides from the whole thread whether that run needs a tile of its
  own. A terminal used to decide on the spot, behind a gate that guessed whether
  the run had anything else to show, and append the tile to the message list
  itself; a failed run also appended an error row there. Neither is appended
  any more, so code reading `Conversation.messages` for a run's no-response
  tile or error row will not find one — read `runOutcomes`. An error before any
  run started still appends its own row, having no run to travel with.
- **Breaking:** the `NoResponseTile.finished`, `.failed` and `.cancelled`
  factories take `runId:` in place of `id:`, and derive the id from it, so a
  tile's id and the run a report about it is filed against cannot disagree.
- **Breaking:** `ToolYieldingState` requires `streaming:`, the streaming state
  the run yielded in. A run that reasons before calling a client tool has that
  reasoning nowhere else, and every way out of the wait needs it to record how
  the run ended.

### Removed

- **Library consumers:** `synthesizeFinishedNoResponse`,
  `synthesizeFailedNoResponse`, `synthesizeCancelledNoResponse` and
  `NoResponseSynthesisResult`. `parkFinishedOutcome`, `parkFailedOutcome` and
  `parkCancelledOutcome` record the outcome in their place.
  `noResponseMessageId`, `runErrorMessageId`, `preRunErrorMessageId` and
  `commitPartialTextOnTerminal` are unchanged and still exported.

### Fixed

- A multi-step answer no longer shows "This message has no text" once per tool
  round. A model response that begins with a tool call opens an empty message
  only to give the call a parent to name, and the timeline rendered it as a
  reply that had said nothing. It is left out, and its work renders with the
  reply it was opened for.
- Each reply shows the work of the model response that produced it. The
  reasoning that opens a response was filed under the previous reply, so a run
  that speaks, works, then answers showed its closing thought above the work
  and the answer rendered bare.
- A run's work stays with that run. A new execution band opened holding the
  last step of the band before it, so an abandoned run's final row appeared at
  the top of the next answer. A run stopped before its reply opened rendered
  below the answer to a later question; it now sits where it happened. A run
  that ends with nothing to say still gets a tile, so the steps the user
  watched have somewhere to render.
- With two tool calls in flight, progress reported by the first renders under
  the first rather than the second.
- A step still running when a run failed or was stopped shows as failed. It was
  settled green whatever the run did, so a stopped run showed its open tool
  call as having succeeded — and a refresh then showed the same call as failed.
- A failed run reports its failure once. It showed both an error row and a tile
  saying the run never answered.
- A run whose connection drops keeps the reply the user was reading, and the
  reasoning behind it. The failure appeared at the same moment the answer
  vanished.
- Reporting a problem, submitting feedback and listing a run's files reach the
  run that produced the reply. Every reply in a multi-step turn used the run
  that happened to finish the turn.
- Returning to a thread fetches its history. The view restored its own copy and
  fetched nothing, so a thread came back without its execution bands, and a run
  stopped before it answered never showed the answer the backend completed and
  stored after the client disconnected. The thread now shows at once as it was
  left and updates when the fetch lands; history decides how every run it read
  ended, and a run still in flight keeps its turn.
- A stored run whose events stop before a terminal event, or could not all be
  read, is recorded as failed, which is what the live path records for the
  same interrupted stream. It used to record no ending at all, so a run with
  nothing else to show had no tile for its work.
- A reply whose only content is whitespace reports that it carries no text
  rather than rendering a bubble holding a space.
- A failed run is logged by its reason and run id, not by the backend's error
  text, which the logging rule keeps out of the log buffer.

## [0.105.1+89] - 2026-09-18

### Added

- The home screen lists every server, and tapping any row opens the lobby on
  that server; a signed-out row signs in first and lands on the same server.
  Home listed only signed-out servers, with one "Go to Lobby" button standing
  in for every connected one, which is gone. Both home and the lobby sidebar
  order servers signed-in, signed-out, then no-auth, alphabetically within
  each; the sidebar then pins the server it is showing. The lobby also accepts
  the server to open as `/lobby?server=<id>`.
- A server tile's menu in the lobby sidebar opens on long-press or right-click.
  Hover never fires on touch, so an unselected tile had no reachable actions
  without first selecting its server.
- A harness for prototyping screens inside the app, so a mockup carries the
  shipped theme, fonts and components: `flutter run -t lib/main_mockups.dart`.
  It toggles breakpoint and brightness, stubs the backend, and ships with a
  first prototype of a thread panel. Nothing in it reaches the app. See
  `docs/mockups.md`.

### Changed

- Server addresses on home and in the lobby are shown without their scheme.
  Adding an `http` server already passes a screen warning that it is not
  encrypted, so the list does not repeat it.
- The delete icon on home appears only where removal cannot fail: not on a
  signed-in server, whose removal needs a round-trip to its identity provider,
  and now on a no-auth server, which had none.
- Every server row reserves the sign-in dot's slot, so titles share one indent.
  No-auth titles sat 20px left of the rest.
- `.fvmrc` is the one place the Flutter SDK version is written, read by CI and
  by the Docker build; the two pins it replaces had already drifted apart. fvm
  itself stays optional, and the `pubspec.yaml` SDK floor is unchanged.

### Fixed

- On the diagnostics screen the Requests/Logs switcher sits with each pane's own
  controls, the filter toggles share one width, and the filters collapse behind
  a labelled control — collapsed by default on a phone, where they otherwise
  crowd out the list. The count and the run scope stay visible while collapsed,
  since they say what the filters are withholding. The controls no longer
  overflow a short viewport or large text — a phone in landscape overflowed by
  17px, and twice the default text size by 467px — and the run scope's label,
  the request heading and the export-failure notice give way rather than
  running off the edge or starving the pane.
- On a phone, the versions screen rendered a backend's address one character
  per line, squeezed by the actions beside it. The address now gets the tile's
  full width, and the actions move below it when both do not fit.

## [0.105.0+88] - 2026-09-10

### Added

- The room info screen now shows the configuration the backend actually sends
  for a skill or a tool. A skill's `extra_parameters` and a tool's
  `extra_parameters` both arrived on the wire and neither was rendered
  anywhere, so a room configured through them looked identically configured
  to one that was not. Both now appear behind the same "Show more" affordance
  the skills card already had. An MCP toolset's `toolset_params` is left
  unrendered on purpose: it is raw transport config and can carry the
  server's credentials. That reduces incidental exposure rather than
  preventing disclosure — the same authorised users already receive the room
  payload — so the other raw maps on the screen still render.

### Changed

- `McpClientToolset.allowedTools` is a non-nullable `List<String>` defaulting
  to empty, and empty means no restriction. The backend gives a missing
  and an empty allow-list one meaning — `_allowed_tools_filter`: "a None or
  empty allow-list means expose every tool the server offers" — so the old
  nullable spelling advertised three states for a two-state field, and its own
  doc comment described the empty case backwards. A consumer can get this
  wrong **without a compile error**: `if (allowedTools != null)` still analyses
  (as a warning) and is now always true, and `allowedTools?.contains(x) ?? true`
  is now always the left branch — both invert an allow-all into a deny-all.
  Read `allowedTools.isNotEmpty` to ask whether a restriction exists.

- `DefaultRoomAgent.retries` is `int?`. It is required and non-null on the
  wire, so an absent or drifted one is malformed; the card omits the row
  rather than stating a retry count the backend never sent.

- `DefaultRoomAgent.modelName` is `String?` and no longer `required`, matching
  the backend's `model_name: str | None`. A null one previously threw and cost
  the room its entire agent card. Interpolating it directly now yields the
  string `"null"`; the room info screen omits the row instead.

- `roomFromJson` no longer accepts `tools` as a list. Every backend revision
  has sent `dict[str, Tool]`; a list now degrades to no tools, logged. Anything
  behind a translating proxy that reshaped it will lose its tool list.

- `RoomSkill.stateTypeSchema` is a `Map<String, dynamic>` defaulting to empty
  rather than a nullable map. Nothing could tell the two apart: the card's
  "Show more" gate and the dialog both read an absent schema and an empty one
  the same way, and this backend sends either a populated schema or null: it
  builds the value with `model_json_schema()`, which always carries at least a
  title and a type. The same compile-invisible hazard as `allowedTools`
  applies — `if (stateTypeSchema != null)` still analyses and is now always
  true. Read `stateTypeSchema.isNotEmpty`.

- A completed thinking step's check icon is muted, reading `onSurfaceVariant`
  rather than `tertiary`. `tertiary` is the slot a whitelabel fills with its
  loudest accent, so beside the green of a completed tool call a warm brand
  made every finished thinking step look like an error. The shipped palette
  looks the same either way.
- CI builds and tests with Flutter 3.41.9. No source changed, and the
  `pubspec.yaml` floor stays at 3.38.4, so consumers are unaffected.

### Removed

- `RoomSkill` no longer carries `license`, `compatibility`, `allowedTools` or
  `metadata`. The backend stopped sending all four in a commit whose own
  subject calls them fossils, so the skills card rendered three rows reading
  "None" for every skill in every room and a "Show more" dialog whose Metadata
  section was always empty. There is no replacement: no backend the client
  talks to has ever populated a skill licence, and `extraParameters` — which
  is new here — carries a different thing, the skill's own configuration.
  Code reading these fields should be deleted. `RoomSkill.stateNamespace` is
  unaffected, and the MCP toolset's `allowedTools` is a different, real field.

- `Room.metadata` is gone, along with its `copyWith` parameter. The backend's
  `Room` model has never declared the field, so it was always an empty map.

- `RoomAgent.displayModelName` is gone from the sealed base. It asserted that
  every agent has a model name over a hierarchy where two of three shapes do
  not, and paid for that by rendering a factory path and an unknown kind under
  a "Model" label. Each shape now names its own row at the call site.

### Fixed

- The agent card labels each agent for what it is. Every agent shared one
  "Model" row fed by a single accessor, so an agent of a kind this client does
  not model read `Model:` followed by its kind, and one whose model name the
  backend left null read `Model:` followed by nothing. Each shape now names its
  own row — Model, Factory or Kind — and a row the backend sent no value for is
  omitted rather than drawn blank.

- A factory agent is recognised at all. The parser discriminated on a `kind`
  field that the backend does not put on the wire for its two real agent
  shapes, so every factory agent fell through to the unknown-kind case and
  rendered nothing but an empty row.

- A room whose agent block cannot be read says so, rather than reporting that
  the room has no agent. Tolerating a malformed block means the room still
  loads, but the card was then stating as fact something it had not read — and
  the same sentence covered a room deliberately configured without an agent.

- One drifted field in a room's configuration no longer discards the entire
  room. The room-config parsers read most fields with a raw cast, so a value
  of an unexpected type — a string where a map belonged, a list where an
  object did — threw out of the field, out of the enclosing skill or tool, and
  out of the whole room, leaving a configured room looking unreachable on the
  strength of one bad key. Each field now degrades to its empty value and logs
  what it saw, which is the policy `parse_utils` already documented and that
  `allow_mcp` and `agui_feature_names` already followed. The same holds one
  level up: a `skills`, `quizzes`, `suggestions`, `mcp_client_toolsets` or
  `agent` block that is not a map at all now costs its own section instead of
  the room. The agent block was already meant to fail soft, but the cast that
  read it ran ahead of the guard that was supposed to catch it.

- A room whose agent, tools, MCP toolsets or skills failed to parse now says so
  where anyone can see it. Those warnings were written straight to
  `dart:developer`, which is the console the debugger attaches to and nothing
  else, so they never reached the diagnostics screen or the backend log sink —
  a room silently missing half its configuration looked, to anyone not running
  a debugger, like a room that had none. The records now go through the log
  manager like every other record, and they name the entry that failed and the
  type that arrived instead of repeating the configuration block they failed
  on, which carried the room's system prompt and the name of its provider-key
  secret.

## [0.104.0+87] - 2026-09-03

### Fixed

- Reopening a thread no longer resets every step time in its events timeline to
  `0.0s`. The times were measured with a clock started when the timeline was
  rebuilt, and rebuilding replays a finished run far faster than it happened,
  so everything that had read correctly while the run was live collapsed to zero
  the moment the thread was loaded again. Step times now come from the times
  the events were emitted with, so the figures on a reopened thread reflect
  time the run spent rather than time the rebuild took. Each reply is measured
  from the moment its own stretch of the run began, so a thread with several
  replies starts each one's figures afresh rather than counting from the
  thread's beginning. A step the stored events cannot place in time — the
  run's error path records some events without one — shows no figure at all
  rather than a zero it cannot stand behind.
- A message carrying no text no longer animates a loading placeholder forever.
  A reply can be closed without any words ever going into it, and every one of
  those sat in the transcript pulsing as though it were still being written —
  several in a row on a single question read as an app that had hung. Any such
  message now reports that it holds no text, while one the server is still
  writing into keeps its placeholder. Why it is empty — a turn that produced
  no words, or words lost in transit — is not something the app can tell from
  the outside, so the wording offers no reason.
- Stopping a reply before its first word no longer leaves an empty message
  behind. A run cut short between the moment a reply opened and its first
  word had nothing on screen to preserve, but one was committed anyway, so
  the transcript kept a blank assistant message that said the assistant had
  answered with nothing — where the truth was that it had been stopped or cut
  off. Nothing is committed when there is neither text nor reasoning to keep,
  which is what the cancel path always intended.
- Bold, italic and links inside a quoted passage now render as written. Any
  emphasis a reply put inside a block quote arrived on screen as plain text —
  the markup was parsed and then discarded, so a quoted sentence lost every
  distinction it carried while the same sentence outside a quote kept them.
  Quoted passages also sit a little wider in their frame and a little tighter
  above and below.

### Removed

- **Library consumers:** `TextMessage.isStreaming`, which nothing in this
  repository set or read. Whether a reply is still being written is a fact
  about the run in progress rather than about a message, and the transcript
  now takes it from the streaming state. Passing the flag to `TextMessage`,
  `TextMessage.create` or `copyWith` no longer compiles; a fork that only
  passed it can drop the argument, and one that read it back was reading
  whatever it had passed, since nothing else ever wrote it.

## [0.103.0+86] - 2026-09-02

### Added

- A module can now declare which of its own screens are reachable without a
  session, so a deployment that adds its own — an intro or welcome page — can
  put it in front of an unauthenticated visitor instead of having it bounced to
  the server list. The declaration sits beside the route it names, so the part
  of the app that builds a screen is the part that says whether it needs a
  sign-in. Declared paths match exactly, so opening one screen does not open
  anything beneath it, and a path that names no route or is written in a form
  that could never match is refused at startup rather than silently ignored.
- A deployment can also choose where a signed-out launch lands, so that screen
  can be the first thing a new user sees rather than somewhere they have to
  navigate to. It moves only that one case: someone returning mid sign-in still
  completes it, and anyone whose stored server is already connected still lands
  in their room list. Naming a screen that would turn a visitor away, or one
  that does not exist, is refused at startup on every launch — not only the
  signed-out ones that would otherwise be the first to show it, so a machine
  that already has a server connected still surfaces the mistake.
- Writing a screen of your own no longer needs a routing dependency of your
  own, for building it or for testing it: the routing types a module declares,
  navigates with and is driven by in a widget test now come from this package
  directly. It is a curated set rather than the whole routing package — the
  types the module extension point's own signatures are written in — so a
  deployment reaching past it still adds that dependency itself.

### Changed

- **Breaking:** `runSoliplexShell` now takes the function that builds the
  configuration rather than the finished configuration — pass `flavor.build`
  where you passed `flavor.build()`, and await the call. Assembling a flavor can
  fail on a configuration mistake, and that failure happened before any screen
  existed: on iOS, macOS and Android the result was not a crash anyone could
  report but a launch that never finished, with the message that named the
  faulty route going nowhere. Building inside the call puts it on screen
  instead.

- **Breaking:** a top-level route whose path omits its leading slash is now
  refused at startup. The routing package requires the slash and checks for it
  nowhere, so such a route silently never matched — a screen that was already
  dead. A deployment carrying one used to lose that screen, or, where it was
  also the route the app opens on, launch into the routing package's own
  "page not found"; it now cannot launch until the path is corrected.
- **Breaking:** `ShellConfig.redirects` is renamed `moduleRedirects` and marked
  as being for tests, and `ShellConfig.redirect` is what a router should now
  install: the same module redirects, composed, with the public-path admission
  already in front of them. Installing the uncomposed ones turned the sign-in
  guard on the screens meant to be exempt — including the sign-in callback,
  which discarded a sign-in in flight — and there was no way to notice from the
  outside. `buildRouter` is unchanged.
- A configuration that is rejected now releases the modules it had already
  built, instead of abandoning them holding a server manager, HTTP clients and
  an inspector. One consequence reaches module authors: `onDispose` can now run
  on a module whose `build()` never did, because a duplicate namespace or a
  theme without its extension is refused before any module is built. Release
  what the constructor took; anything `build()` creates has to tolerate being
  absent. Teardown also continues past a module that fails it, so one module
  throwing no longer strands the ones registered before it.
- A deployment that already depends on `go_router` may see the analyzer report
  its own import as `unnecessary_import` in files that use only the routing
  types this package now re-exports. Deleting the import resolves it; nothing
  behaves differently, and a file reaching for anything beyond those types still
  needs it.
- The line under the composer now reads "<app name> is AI and can make
  mistakes.", and it renders on every deployment. It previously named the
  room's confidentiality level, which meant it appeared only where a
  classification vocabulary had been declared — so a deployment that declared
  none carried no caveat at all, while the caveat that a model can be wrong is
  true of all of them. The marking band above the conversation is unchanged and
  still appears only where a vocabulary is configured.

## [0.102.0+85] - 2026-08-28

### Added

- A run that ended without an answer now offers to report it, from the failure's
  own place in the transcript rather than from a banner that can be dismissed
  and does not survive a reload. A run the backend reported as failed offers to
  view or add to the note already filed for it; a run that finished without
  saying anything offers to report the problem. The note on file is read before
  it is shown, because submitting replaces it — so an edit adds to what is there
  instead of destroying it, and a note that could not be read is said to be
  unread rather than shown as absent. A report that does not reach the server
  leaves the dialog open with the text intact, and the warning that submitting
  replaces an existing note stays on screen while that error shows — a retry is
  when it matters most. The dialog is wide enough for that warning to be read
  in full.
- A run that fails now files a thumbs-down feedback record for itself, so the
  failure becomes discoverable. The backend records the error as it streams but
  keeps no queryable run status, and feedback is the only table an
  application-level query reaches — so a failed run was recorded and invisible
  to every such query. Only failures the backend itself reported are filed: a
  dropped connection is not, because the backend keeps such a run alive for the
  client to reconnect to and it often completes, and filing would record a
  successful run as failed. An unclassified failure is logged against its run
  instead of filed, since it may name a fault on this side rather than a
  backend outcome. The record names the failure's classification, the run's own
  error text and the client version, so two failed runs can be told apart in a
  review queue without opening either.

### Fixed

- Stopping a run while it was still thinking no longer blanks the exchange. The
  transcript kept nothing at all — no tile, no reasoning, no error row —
  whenever the stop landed before the first reasoning content arrived or while
  a tool call was still in flight, because the only copy of what was on screen
  lived in streaming state that the stop discarded. A cancelled run now keeps
  whatever had been shown, and still records nothing when nothing had been.
- The attached-files panel no longer strands open, and no longer reopens by
  itself. The control that opens it is the only one that closes it, and it is
  withdrawn once neither upload scope has anything left to show — so dismissing
  the last row left the panel holding up to 40% of the viewport for the rest of
  the visit with nothing able to collapse it. The request to open it is now
  withdrawn with the control, so a later upload no longer springs the panel back
  open over the conversation with no tap behind it.
- A room's uploaded-file list no longer shows a permanent error row when the
  installation configures no upload path for that scope. The server reports
  that by having no list to give, which read as a failure to reach one. The same
  bare 404 also answers an unknown room and one the caller may no longer read,
  so a list already on screen is kept and the refusal recorded instead of being
  silently emptied.
- A file picked in the welcome composer, before the thread it was destined for
  exists, no longer fails silently. Such a pick is recorded against the room
  scope, there being no thread yet to route it to, and that scope's surfaces
  were shown only for rooms that accept room uploads — so in a room that
  accepts only thread uploads the failure had nowhere to render.
- The file-attach button no longer disappears from a thread once that thread
  has a finished run. Attachment support was read from a `bubble-sandbox`
  namespace in the thread's replayed AG-UI state, which the backend no longer
  writes, so any thread whose state carried another namespace resolved to a
  hard "unsupported". Both scopes now read the room's capability, which is what
  the server actually gates uploads on.
- An upload refused for lack of permission now says so. The 403 branch tested
  `AuthException`, but the transport raises `PermissionDeniedException` for
  403, so the branch never ran and the server's own wording was shown instead.
- An upload to a scope the server has no upload path configured for (405) now
  reports that, rather than passing the backend's internal wording through.
- Tearing down a cancelled SSE subscription now observes the future
  `StreamSubscription.cancel()` returns, so an error raised while the stream
  generator unwinds — the transport's injected `CancelledException` among them
  — no longer reaches the zone unhandled. Applies to the four teardown sites
  in `RunOrchestrator`; other unguarded callbacks on the cancel path are
  unchanged.
- The upload request-body pipe observes that future too, on both the Dart and
  the Cupertino client, so an error raised while the multipart body unwinds no
  longer reaches the zone.
- Cancellation is now observable to client-side tools and session extensions.
  `AgentSession` owns a cancellation signal for the session's lifetime instead
  of exposing `RunOrchestrator`'s request-scoped token, which is absent for the
  whole tool-execution window and at extension-attach time — so a tool polling
  `ToolExecutionContext.cancelToken` never saw a cancel, and a pending tool
  approval was not denied when the session was cancelled.
- Cancelling an upload on iOS and macOS reports the cancellation rather than a
  network failure. NSURLSession surfaces an aborted upload as a client error,
  so the cancel arrived as a `NetworkException` and the upload was shown as
  failed instead of cancelled.
- Pressing Stop denies a pending tool approval even when the run already
  failed, instead of leaving the approval unresolved.
- A session cancelled while its extensions are attaching no longer starts a
  backend run.
- The fallback from the native HTTP client to `DartHttpClient` is recorded
  instead of downgrading silently.
- Errors contained inside the HTTP stack reach the app's log sink from the
  platform clients, and are rendered without echoing the input they were
  thrown over.
- Pressing Stop always leaves the session in a terminal state.
  `AgentSession.cancel()` previously let a throw from the orchestrator escape
  into the widget callback that pressed the button, where Flutter printed it
  and carried on: the press did nothing, the run kept streaming with no way to
  reach it again, and the runtime waited on the session's result forever,
  stalling every queued spawn behind it.
- A run that throws instead of reaching a terminal state now settles the
  session rather than stranding it, for the same reason.
- Cancelling a spawn on a torn-down room or thread view no longer crashes.
  `RoomState.cancelSpawn` and `ThreadViewState.cancelRun` wrote a signal their
  own `dispose` had already disposed, which raises rather than being ignored;
  every other method on both classes already returned early.

### Added

- `Room.acceptsRoomUploads` and `Room.acceptsThreadUploads` carry the server's
  per-scope upload capability, each folding in the sandbox skill and the
  installation's upload path for that scope. They replace inferring the answer
  from the room's skill list, which could not see the upload path at all.
- Uploading to a room is offered only to administrators, and only once the server
  has said so. The server has always required one, and the refusal used to
  arrive after the user had chosen a file. Members still see the room's
  uploaded files — the agent cites them — and the controls are replaced in
  place by a line naming who adds them, so a room that already has files
  explains the absence as readily as an empty one. The answer is asked once per
  signed-in session and dropped both when that session ends and when the
  signed-in identity changes — signing in from an expired session never passes
  through a signed-out state, so neither trigger covers the other.

  A check that cannot answer withholds the controls and says only that. The
  upload authorizes through the same installation-side administrator check this
  answer comes from, so a check that cannot answer cannot authorize either, and
  offering the controls would offer an action whose every use fails — a folder
  of N files sent in full to be refused N times. It does not borrow the
  refusal's wording, which names who does add the files and so asserts
  something about the user that nothing established; a retry sits beside it
  instead. The controls render in their loading state for at most three
  seconds, because the request queues behind every other one to that server —
  but the bound does not end the request, and an answer arriving later still
  replaces what the bound wrote, in either direction. A refusal the server
  delivers over 403 is an answer and withholds the controls, but unlike one
  delivered over 200 it is not kept for the session: that one is the
  installation's, while a 403 may be a gateway's, so the next screen asks again
  rather than locking out an administrator it was never about. Failures are
  recorded.

- A server that reports no upload capability is recorded once, rather than
  silently withholding every attach control. Both the room listing and a
  single-room fetch report it, so a deep link into a room is covered too, and a
  field of the wrong type costs its own value instead of dropping the whole
  room from the lobby.
- `installUncaughtErrorLogging()` records errors no `catch` in the app saw —
  the framework's, via `FlutterError.onError`, and the root zone's unhandled
  asynchronous ones, via `PlatformDispatcher.onError` — into the same log sinks
  the diagnostics screen reads. Both are additive: the framework's own console
  dump and the platform's report of an unhandled error still happen. Host apps
  embedding this package as a library can call it alongside `installLogSinks()`.

### Changed

- **Breaking (library):** `Room.supportsAttachments` is replaced by
  `Room.acceptsRoomUploads` and `Room.acceptsThreadUploads`. The server gates
  room and thread uploads on separate installation settings, so an unqualified
  name had to silently pick one.
- **Breaking (library):** `sandboxSkillName` is removed. Nothing infers upload
  capability from the skill list any more, so it named a wire key no decision
  reads. This requires a backend that publishes `has_room_uploads` and
  `has_thread_uploads`.
- **Breaking (library):** `ThreadHistory.supportsAttachments` is removed.
  Nothing produces the state it read, and it has no replacement — attachment
  support is a property of the room, not of one of its threads.
- Room Information reports attachments per scope, as `Room attachments` and
  `Thread attachments`, instead of a single row that could not show a
  deployment configured for one scope but not the other.
- **Breaking (library):** `AgentSession.cancelToken` is now scoped to the
  session rather than the active request: it is one instance for the session's
  lifetime, cancelled by `cancel()` or `dispose()`. It previously answered a
  fresh, never-cancelled token whenever no request was in flight.
- `DartHttpClient`, `CupertinoHttpClient`, `WebXhrHttpClient` and
  `createPlatformClient` accept an optional `onDiagnostic` handler, defaulting
  to `dart:developer` as the other clients in the stack already did.

## [0.101.0+84] - 2026-08-21

### Added

- Public logging API for apps embedding this package as a library:
  `installLogSinks()`, `LogManager`, `Logger`, `LogRecord`, `LogLevel`, the
  `LogSink` interface, the console, stdout and memory sinks, and
  `LoggerFactory` — which carries `LogManager.getLogger`, and without which the
  exported `Logger` could never be obtained.
- `describeFailure` in the logging API, which renders a caught exception for a
  log record without echoing the input it was thrown over.

### Fixed

- Decode failures no longer carry the data they failed on into the log buffer
  the diagnostics screen displays and can export to a file.
  `FormatException.toString()` embeds roughly 78 characters of its source, so a
  corrupt stored session logged its access and refresh tokens and a corrupt
  composer entry logged the user's unsent draft. Thirteen sites now record the
  failure's reason and position instead of the exception object, and keep the
  stack trace.
- A token refresh that fails for an unexpected reason now records what
  happened. `unknownError` collapsed five distinct failures and the exception
  was discarded, so the log could report that a refresh failed but never why —
  the case behind sessions that could only be recovered by deleting and
  re-adding the server.
- A response body that cannot be decoded is now reported by its content type
  and size instead of by quoting the body, which named a credential when the
  endpoint returning it was the MCP token, and which surfaced in the on-screen
  error text as well as the log.
- Apps embedding this package as a library can now get logging. `LogManager`
  discards every record when no sink is registered, and the function that
  registers them was reachable only through a `src/` path with the logging
  package not re-exported, so a host writing its own `main()` had no supported
  way to turn logging on. Installing sinks stays the host's decision — nothing
  is registered on its behalf.
- The file picker's boot-time cache cleanup (Android and iOS) no longer fails
  silently. The plugin reports a failed delete by resolving with `false`, or
  `null` when Android has no attached activity, so the result is now checked as
  well as the throw.

## [0.100.0+83] - 2026-08-20

### Changed

- The Diagnostics screen now shows the app's own log records beside the
  network requests, and can save both as a single plain-text report. The
  records are the half of a failure the request list cannot show — why a probe
  gave up, what the platform error behind a friendly message actually was,
  whether a name resolves — and reading them used to mean attaching a debugger
  or launching from a terminal, neither of which is true of an installed app
  on a device. A `Requests` / `Logs` switch chooses the pane; clearing takes
  whichever one is showing, while the saved report always carries both,
  unfiltered, so nothing looks absent that was only filtered out. The report
  gives every exchange an outcome, including one still in flight, since a
  request that never came back is usually the reason for saving a report at
  all, and it times everything in UTC so it can be read beside a server's own
  logs. The sign-in screen's ⓘ button becomes a ⋮ menu offering Diagnostics
  and Versions, the same pair the room and lobby menus already offer, so the
  screen can be reached without a connected server — a user who cannot sign in
  has no route through the lobby, and that is exactly when the records are
  worth reading.

- A failed sign-in or connection now leaves a record behind. Until now the app
  logged through `dart:developer`, whose entries only exist while a debugger is
  attached, so nothing survived in the builds where these failures actually get
  reported — the user saw one friendly sentence and there was no way to tell a
  name that does not resolve from a name that resolves while something above DNS
  blocks the request, or from a session the app already believed was live. Log
  records are now retained in the app itself, and a failed connection attempt
  records every address it tried, the platform error behind the friendly message,
  how long it took, and whether the name resolves when asked directly. A server
  restored as connected on credentials that had already expired — which opens the
  app as if signed in and then fails every call — is called out specifically.

- The developer menu entry that opens the captured HTTP traffic is now
  called Diagnostics, matching the module behind it, and the route it opens
  is `/diagnostics` rather than `/diagnostics/network`. The screen shows the
  same captured requests it always has.

- The iOS build declares one minimum OS version throughout. The app has
  required iOS 16 since the platform was configured, but the bundled
  `App.framework` still announced 13.0, so the two disagreed about the oldest
  system the build supports. Both now read 16.0. Apple reads only the app's own
  value, so the version the App Store enforces is unchanged.

## [0.99.3+82] - 2026-08-19

### Changed

- Failure messages can now be selected and copied. Until now the transcript was
  the only place text could be selected, which left the strings worth reporting
  — the exception behind a failed load or send, the reason a connection or
  sign-in was refused, an upload's error, the detail behind a failed sign-out —
  readable but impossible to get out of the app except by retyping. The
  send-failure banner also gains a copy button, because it shows at most two
  lines and a drag can only take the text that was painted. Server maintenance
  and outage notices are selectable for the same reason: they are written to be
  acted on elsewhere. Attached filenames can be selected alongside the upload
  errors beside them. A room's details are selectable throughout — the model
  name, provider, tool kinds and skill fields a user would quote when asking
  about a room's setup.
- Typing on the connect screen while the URL field has lost focus no longer
  swallows the first character. The field only takes focus after the keystroke
  has been dispatched, so until now that character went nowhere; it is now
  entered along with the focus. A keystroke only counts as typing, so a shortcut
  chord keeps its meaning and leaves any selection alone, control keys enter
  nothing, and a keystroke aimed at a dialog over the screen no longer reaches
  the field behind it.
- The full-size image and SVG viewer now has a close button in its top-right
  corner. Tapping the backdrop already dismissed it, but nothing said so: on a
  full-bleed image there is no visible backdrop to aim at, and a screen reader
  user had nothing to land on at all. The viewer's own rotate and reset controls
  move to the opposite corner to keep both reachable.
- The information level under the composer now reads "Information level is:
  LEVEL" and sits tighter to the composer, so the level itself is what the line
  ends on rather than trailing off into words that repeat what the screen
  already shows.

### Fixed

- A status message that operators withdraw now clears within one poll instead
  of lingering for hours. The app asked for the same address on every poll, so
  a browser or system HTTP cache was free to answer from the copy it already
  held; with the file served without any statement of how long it stays good,
  those caches fall back to a guess proportional to the file's age, which for a
  message posted days earlier runs to hours. Each poll now carries a value no
  earlier poll used, which no cache can have an answer for. Edits to a posted
  message reach readers on the same schedule.

## [0.99.2+81] - 2026-08-17

### Added

- The room's confidentiality marking is shown inside the chat, where until now
  it could only be read from the lobby: as a band across the conversation in
  the level's own colors, directly under whatever names the room, and as a line
  under the composer — "Information level is X for this room" — in the slot
  other chat products give their standing caveat, so the marking is the last
  thing read before a message is sent. The marking gets a row of its own rather
  than a place in the header, because a marking is a fixed cost and a header's
  width is not: sharing that width, a long marking leaves nothing of the room
  name at the sizes phones and split-screen tablets run at. Both are suppressed
  on a deployment that configures no markings, as the lobby's badge already is.
  Like every other marking in the app, both show the deployment's default
  level: no per-room value exists yet.

### Changed

- A server's address now reads without its `http(s)://` scheme everywhere it
  names a server compactly — the room header, the lobby's app bar title on
  narrow layouts, and the server sidebar tile — so the same server reads the
  same way on both sides of the layout breakpoint. In the room header a link
  glyph leads the line in the scheme's place. A server that reports a
  human-readable name still shows that name, untouched.
- The lobby's two-pane layout drops the title band that named the selected
  server above the room list. The sidebar beside it already names the server,
  so the band repeated what was on screen.

### Fixed

- A deployment whose marking ladder starts at the design system's neutral
  built-in level no longer suppresses every marking in the app. Whether a
  marking is shown now follows from what the deployment declared rather than
  from what its lowest level happens to look like, so a room sitting at the
  bottom rung reads as marked instead of as unmarked.
- The room header no longer clips the server address at enlarged OS text sizes.
  An app bar's toolbar is a fixed-height box that clips an oversized title
  without reporting anything, and the header stacks the room name over the
  server it belongs to; past a certain system text size those two lines stop
  fitting and the address loses its descenders. The toolbar now sizes itself to
  the title it has to carry. It reproduces only with the OS text size raised, so
  a stock emulator does not show it.
- The app bar no longer takes on a blue cast once content scrolls beneath it.
  Material tints a scrolled-under bar toward the brand's own accent color, so on
  mobile the bar shifted away from the surfaces around it the moment the
  conversation moved under it. The bar now stays flat on every platform and at
  every scroll position, with its bottom border as the only separator.

## [0.99.1+80] - 2026-08-06

### Added

- Attached images are numbered, so one can be referred to in conversation —
  "what does the sign in image 7 say?". The number runs across the whole thread
  rather than restarting each message, so it names one image for as long as the
  thread lasts. It is badged on the thumbnail, and carried on the marker in the
  sentence wherever the message has text for a marker to sit in. The same number
  is sent to the model as a short text label beside each image, which is what
  gives it a name to answer to: an image block's own metadata is not shown to
  the model. An attachment that cannot be shown still spends its number, so
  nothing after it is renumbered into a number already used, and it is sent as
  neither an image nor a note that one is missing — asked about a number nothing
  carries, a model can only say it has no such image, whereas announcing the
  absence invites it to guess at what it cannot see. An attachment that was
  never numbered — from a payload that carries none — is shown and sent without
  one.

### Changed

- A user message's images no longer sit inline in the sentence at full size.
  The attachments now form a row of thumbnails above the message, and each one
  leaves a small marker in the sentence at the spot it was written, so the text
  reads exactly as it was typed and the order the images were placed in stays
  visible. The marker is text-scale deliberately — a thumbnail set into a line
  of body text makes that one line as tall as the picture, which breaks the
  paragraph around it. A message carrying attachments and no text of its own
  shows the thumbnails alone — with no sentence to hold a place in, markers
  would be the same row twice. Tapping an image's thumbnail or its marker opens
  every image in that message in the zoomable browser, starting at the one
  tapped. An image whose bytes will not decode, and an attachment that could not
  be rebuilt at all, each keep both their thumbnail and their marker so neither
  the row nor the sentence shifts around a loss, though neither opens anything;
  the tooltip and screen-reader announcement naming what is missing are
  unchanged.

## [0.99.0+79] - 2026-08-06

### Added

- Images can be attached to a message. An add-image button beside the composer
  opens the platform's image picker, and each image picked lands at the caret as
  a chip, so a sentence can be written around its images and reaches the model
  in the order they sit in. Several can be picked at once; on iOS a multi-pick
  may arrive in a different order from the one it was chosen in, which the
  platform does not report. The button is offered in every room: an inline image
  is a property of the model, not of the room's skills, so it does not depend on
  the paperclip's sandbox capability. Once picked, bytes are sent untouched —
  nothing in the app decodes, re-encodes, or scales them, so a PNG cannot be
  inflated, a photo's EXIF cannot be stripped, and an animated GIF keeps its
  frames. PNG, JPEG, WebP and GIF are accepted, up to four images and 15 MB a
  message; an image is typed by what its bytes hold rather than by its name, so
  one saved under a misleading extension is recognised for what it is. Anything
  the message cannot carry is left out rather than sent, and said so in a line
  under the composer that a screen reader announces — by name where the file
  itself is the problem, as a limit where the message is. On iOS the picker is
  asked for a compatible representation, so a photo an iPhone shot as HEIC
  arrives as JPEG — re-encoded by the system before the app sees it — and the
  copy the picker leaves behind is discarded as soon as the app is done with it,
  whether or not it could be read.
- On a composer narrower than a tablet, the document filter and thread upload
  now share one menu of labelled items — `Filter documents` and `Upload
  files…`, plus `Upload folder…` wherever folders can be picked — so the text
  field keeps a usable width with the add-image button beside it. At tablet
  width and above all three stay separate buttons.

- **Library consumers:** `soliplex_client` exports a `MessagePart` type —
  `TextPart` for a run of text, `ImagePart` for image bytes with their MIME
  type — and an optional `parts` list on `TextMessage`. A user message carrying
  parts is sent as AG-UI multimodal content with each image inlined as base64,
  so text and images reach the model interleaved in the order given. A message
  without parts is unchanged on the wire. The multimodal form is used only when
  a part is not text: a list holding nothing but text, or nothing at all, falls
  back to the plain string, because an empty content array makes the backend
  discard the message's turn without reporting an error. A message composed as
  plain text carries a single text run, so no screen behaves differently.
- **Library consumers:** `TextMessage.fromParts` builds a user message from an
  ordered part list, deriving `text` from the parts so a caller of it cannot let
  the two disagree, and a `plainText` getter on `List<MessagePart>` flattens a
  part list to its text alone — runs concatenated in order, images dropped.
  `fromParts` throws `ArgumentError` for a part list carrying neither an
  attachment nor any text, because such a payload reaches the wire as empty
  content and the backend discards the turn without reporting an error.
- **Library consumers:** `MissingAttachmentPart` is a third `MessagePart`
  alongside `TextPart` and `ImagePart`, standing in for an attachment a message
  was sent with whose content cannot be rebuilt, and carrying the declared MIME
  type and a `MissingAttachmentReason` (`undecodable`, `unsupportedType`,
  `remoteSource`). It has no wire form and is dropped when a message is
  converted for sending. A `hasAttachment` getter on `List<MessagePart>`
  reports whether any part carries something other than text. Code that
  switches over `MessagePart` exhaustively gains a case.
- A user message carrying image parts now renders them in its bubble: text runs
  read as text and each image sits inline where it was placed, so a sentence
  written around its images still reads as one sentence. Tapping an image opens
  every image in that message in the zoomable browser, starting at the tapped
  one, so a photo that arrived sideways can be rotated. An image whose bytes
  will not decode, and an attachment that could not be rebuilt at all, each show
  a placeholder in their own slot. Because the glyph looks the same whichever
  loss produced it, the slot says what is missing — and the kind of file it was
  — as a tooltip on hover or long-press, and as the screen reader's
  announcement. A message with no parts renders exactly as before.

### Changed

- The chat composer's controller can carry images inline in its text — one
  code unit each, rendered as a chip and split back out into an ordered part
  list on send. A composer holding none delegates its rendering whole to
  `TextEditingController`, IME composition underline included, so a screen
  without images behaves exactly as before.
- A composer draft held across a failed send or an authentication round trip
  keeps each image's position, as a placeholder the user removes before
  sending. Bytes are
  deliberately not persisted — drafts live in `SharedPreferences`, which
  Android reads whole into memory at first access — and the source images are
  still on the device. Dropping the images silently instead would send a
  sentence written around pictures that are no longer in it. A draft of images
  and no caption is kept too, where an image-only payload previously flattened
  to an empty string and left an older draft in the slot to be restored in its
  place.
- **Breaking (library consumers):** the send path carries an ordered
  `List<MessagePart>` where it previously carried a `String`. This affects
  `AgentRuntime.spawn` and `MultiServerRuntime.spawn` (`prompt`), and
  `AgentSession.start` (`userMessage`). Wrap an existing call's text in a
  single part to migrate: `prompt: 'Hello'` becomes
  `prompt: [TextPart('Hello')]`. The text-only APIs for spawning a child agent
  from a tool — `spawnChild`, `delegateTask` — and the `AgentApi` platform
  callback are unchanged, since a prompt from those sources is always text.
  Nothing about a sent message changes on the wire, and no screen behaves
  differently: a message composed as plain text still travels as a bare string.
  A draft held across an authentication round trip still restores its text.
  Code reading a conversation does see one difference: the echo of a sent
  message now always carries `parts`, where it previously carried none.
- **Library consumers:** thread history no longer fabricates
  `TEXT_MESSAGE_START` / `CONTENT` / `END` events for a user message. The
  backend never streams the user's own turn, so history now rebuilds that
  message directly from the run's persisted input and appends it ahead of the
  run's real events — the same shape the live path already used, where the
  message is seeded into the conversation before the stream opens. The messages
  a thread reconstructs to are unchanged, including their order and timestamps.
  Two consequences for code reading `ThreadHistory.runs`: a run's event list no
  longer carries those three synthetic events, and for any run whose input
  carried a user message, the ids of its `DroppedEventMessage`s
  (`dropped-<runId>-<index>`) shift by three, since the index now refers to the
  run's actual wire payload.

### Fixed

- Reloading a thread now restores the images a user message was sent with. A
  message whose content was an ordered list of parts previously lost all of it,
  its text included, and came back blank; it now hydrates into the same ordered
  parts with its text re-derived from them. Content the app has no way to hold —
  an image given as a URL instead of bytes, audio, video or a document, or bytes
  that will not decode — becomes a placeholder in the slot it occupied, so the
  message reports what it was sent with instead of reading as though it never
  carried an attachment. Such a placeholder has no content to send, so a
  reloaded message goes back to the model without that attachment.
- A malformed piece of a user message costs no more than itself. Each element of
  an ordered payload is read on its own, so one entry this protocol version
  cannot name leaves its siblings intact — the message's text and its readable
  images alike — where before a single unreadable element blanked the whole
  message. Whatever cannot be read is logged with the message, run and thread it
  belongs to, and no single message or run can fail a thread's history load.
- A user message whose id is blank on the wire no longer swallows the turns
  after it. Such an id was taken at face value and keyed every blank-id turn in
  a thread to the same message, so all but the first lost its bubble and their
  citations piled onto one turn; a blank id is now treated as absent and the
  message is keyed to its run instead. A run entry whose own `run_id` is blank
  is rejected for the same reason, since that id is what a message without one
  falls back to.
- A run whose stored events end before any terminal event no longer hands its
  half-streamed reply to the run after it, where that run's terminal event
  committed the text under the wrong run and out of order. Streaming state is
  now scoped to the run it belongs to, since each run is its own stream.
- Pressing the platform's paste chord in a room — Cmd+V on macOS and iOS, Ctrl+V
  elsewhere — no longer does nothing when the composer is unfocused. One keypress
  now moves focus to the composer and inserts the clipboard's text, over the
  composer's selection when it has one. Every other chord keeps its meaning: copy
  and select-all still belong to the transcript, and a chord that is not the
  running platform's paste chord is left alone. Only text is read: with no text
  on the clipboard focus still moves and nothing is inserted. The chord does
  nothing at all while a thread is still loading its messages or while a reply is
  streaming, since the composer takes no text in either state. Each press inserts
  the clipboard once, including a second press made while the first is still
  waiting on a slow clipboard; holding the chord down repeats through the
  platform's own paste, as it does in any focused field. On browsers that withhold
  clipboard reads from a page, the first press moves focus and a second pastes
  through the browser's own path.
- Typing or pasting with the navigation drawer open no longer moves focus to the
  composer behind it, or routes clipboard text there.

## [0.98.2+78] - 2026-08-04

### Changed

- The execution timeline renders an activity from the AG-UI envelope rather than
  from a skill-specific schema. AG-UI defines an activity as an id-keyed store of
  opaque `content`, and names no vocabulary for what is inside it — so
  `skill_tool_call` / `skill_tool_result`, with their `tool_name` / `args` /
  `result` / `status` keys, were one backend's convention riding inside a spec
  envelope, and that backend no longer emits them. Any `activityType` now gets a
  row, labelled by its type, disclosing its content; previously every type but
  those two was dropped before reaching the screen. One reading of the old
  convention survives, because it is what keeps threads recorded before the
  backend change legible: a row takes its label from `content['tool_name']` when
  that is a non-empty string, so those rows still read `search` and `cite` rather
  than `skill_tool_call`. Absent or wrong-typed, the label falls back to the
  activity type rather than the row vanishing.
- An activity row discloses its whole content, so replaying an older thread shows
  every key the record carried. It used to show a single argument picked out of an
  `args` payload, which hid the rest of the record — and which only had an `args`
  payload to read because the fold synthesized one (see below).
- An activity row no longer shows a status icon or a status word, and its label
  no longer shimmers while the activity is in flight. AG-UI's activity events
  carry no status field and no stored record carries a `status` key, so all three
  were synthesized from the `activityType` string: a settled row showed a success
  check because its type read `skill_tool_result`, a value that did not
  distinguish a completed call from a failed one. The row no longer reserves the
  icon's width either; a nested row's indent already lands its chevron on the
  label of the step it belongs to.
- A replacing activity snapshot now stores its content verbatim. The fold used to
  carry a call phase's `args` onto the result snapshot that replaced it, to keep
  one row rendering its inputs across the boundary. AG-UI's `replace` is
  destructive, so carrying a key across it presented a record state no backend
  ever sent; with content opaque, nothing in that layer can know which keys would
  be worth carrying anyway. A key the new snapshot omits now stays omitted. A
  stored call/result pair still renders as one row, disclosing the result.
- An activity snapshot no longer sets the streaming phase label. It was read from
  `content['tool_name']`, announcing a tool call from a payload the protocol says
  nothing about; `TOOL_CALL_START` is the event that names a tool, and it already
  sets the label.
- A citation is labelled by its document's filename in preference to the
  document's title; the title is the fallback when the URI names no file — a
  URI that is an id rather than a path included, so a document addressed by a
  bare UUID still reads by its title rather than by the id. A title that is
  only whitespace is no longer a label either; such a citation reads
  `Unknown Document` instead of rendering an empty one. The
  filename identifies the file a chunk came from — it names an embedded file
  rather than the PDF it was found in, and it matches how the same document is
  labelled in the list and the picker. *The preference itself* has no visible
  effect unless the backend is configured to generate document titles, since it
  otherwise sends none; **a deployment that does have titles will see every
  citation relabelled**, in the citation row, in a copied citation, and in the
  chunk preview's heading.
- Every document's display name is percent-decoded and has any query string or
  fragment dropped, not just an attachment's, since all of them now read one
  parse of the URI. `annual%20report.pdf` reads `annual report.pdf`, and
  `handbook.pdf#page=3` reads `handbook.pdf`. A URI that carries its filename in
  a query string rather than its path shows the last path segment instead —
  `/download?file=report.pdf` shows `download`. A filename holding an unescaped
  `#` is cut there, so `invoice#1234.xlsx` reads `invoice`: from the URI string
  alone that `#` and a `#page=` fragment are the same shape, and two such
  documents differing only after the `#` become one label and one glyph.

- An expanded citation shows the cited document's title, which nothing displayed
  before: the row's own label is the filename, so a title had no home. The row
  is absent entirely — its label included — for a document with no title, which
  is every document unless the backend is configured to generate them, and for
  one whose row label is already the title, so the same string is never printed
  twice.
- A citation's PDF preview affordance reads the cited file's name rather than
  the raw URI, so a PDF addressed with a page fragment or a trailing escape —
  `handbook.pdf#page=3` — keeps its preview button instead of losing it to a
  URI that no longer ends in `.pdf`. This was the last file-type check not
  routed through the URI parse; an embedded file is still typed as itself, so a
  spreadsheet inside a PDF offers no page preview.
- A document's origin link carries its whole address on hover, wherever that
  link appears — a citation, the document picker, the room's document list. The
  link text keeps host and path alone — dropping the scheme, any credentials
  and port, the query and the fragment — and then ellipsizes what remains, so
  the address actually being opened could not be read. Two addresses differing
  only by port read identically without it.

### Fixed

- An expanded activity row's body clamps to eight lines with a "Show more"
  control, the way a tool call's arguments and result already did. It rendered in
  full before, on the assumption that an activity's detail was a short query —
  true while the row showed a query, false once it showed a whole content payload
  with a retrieval result inside, at which point one open row buried every row
  below it.
- A file embedded in a PDF is named and typed as itself. The backend ingests one
  as its own document and records the relationship in the document URI, which
  three separate places used to interpret three different ways: the document list
  and picker showed the container's name with the whole URI fragment glued on, the
  file-type glyph described the container rather than the embedded file, and a
  citation of the embedded file was labelled with the container's name. All three
  now read one parse of the URI, so an attachment shows its own decoded filename
  and its own glyph wherever it appears, and a citation names the document the
  text actually came from.
- A citation of an embedded file names the documents containing it, beneath the
  file's own name — `in annual-report.pdf`, chaining through each level when a
  file is embedded two deep. Now that a citation names the embedded file rather
  than its container, nothing else said where it lives: a configured browser
  link drops the URI fragment the relationship is encoded in, and the raw URI
  shown in that link's absence is one ellipsized line of percent-encoded text.
  Each line holds to one line, so a citation is the same height whatever its
  names run to, and one hover covers both — which also recovers a long filename
  on a citation of a document that is embedded in nothing, where before there
  was no way to read a name once it was cut.
- A document whose URI names no file — one ending in a slash — no longer renders a
  blank label in the list, the picker or the attachment chips, and no longer
  renders a blank citation. In the list it falls back to the document's title,
  then to the raw URI, which is the only string left that tells one such row from
  another; a citation with no title reads "Unknown Document". A title that reads
  as nothing but whitespace is passed over rather than taken, and a name that
  decodes to nothing falls back the same way, rather than rendering as an
  invisible label.
- A display name is trimmed, so a filename delivered with escaped padding
  (`report.pdf%20`) no longer renders with invisible whitespace, nor loses its
  file-type glyph to an extension that still carried the padding.
- A row for an embedded file names the document containing it, in the room's
  document list and in the document picker — `in annual-report.pdf`, chaining
  through each level when a file is embedded two deep. Searching a container's
  name has always returned the files embedded in it too, because an embedded
  file's URI contains its container's; those rows arrived labelled only with
  their own filename, with nothing saying why they matched.
- A row name too long for its column can be read in full by hovering it, on both
  surfaces, and on the composer's document chips. Each name holds to one line so
  a row's height does not depend on what it is called, and the URI beneath it is
  percent-encoded, so a cut name had no decoded form to be read anywhere.
- Expanding a document in the room's document list shows its title, when the
  backend supplied one and it says something the row's own label does not. Nothing
  displayed the title once the filename became the label; with title generation
  off — the default — this shows nothing.
- A document the backend sent no title for now carries none, rather than carrying
  its own URI as a stand-in title. Apart from the whitespace case above, the name
  every surface renders is unchanged: the fallback to the URI moved to where the
  label is chosen, so asking whether the backend titled a document now has a
  straight answer.

## [0.98.1+77] - 2026-07-31

### Fixed

- Citations render again. The backend now carries a run's cited set in a single
  `STATE_SNAPSHOT` emitted just before `RUN_FINISHED`, in place of the
  per-invocation `STATE_DELTA` stream it used to emit. Both frontend
  accumulation sites were gated on `STATE_DELTA`, so every turn resolved zero
  sources — live and on reload, with nothing logged. A turn now seeds the
  run-scoped state keys (`citations`, `searches`, `executions`) empty, which
  makes any namespace carrying citations in the terminal snapshot definitionally
  that run's, and both the live orchestrator and thread replay accumulate the
  snapshot. Requests shrink as a side effect: `searches` carries base64 figure
  bytes and `executions` captured stdout, and neither is echoed back for the
  backend to discard any more.
- The state-delta path is unchanged and still needed — the run-feedback tool
  emits a state delta of its own, and a thread recorded before the backend
  change replays as deltas. One limitation comes with replaying such a thread in
  a room that routes more than one retrieval capability: its stored snapshot
  really does echo a prior run's `citations`, and nothing in the record
  distinguishes that echo from a genuine retrieval, so a turn whose namespace
  was never invoked can show the stale sources that namespace last cited. Rooms
  with a single retrieval capability are unaffected.
- Chunk previews no longer inherit a server-side default. `expand` was declared
  `true` on `getChunkVisualization` but only transmitted when it was `false`, so
  the default path sent no parameter at all and took whatever the server picked
  — a default that has since flipped to `false`. The client now always transmits
  the value and declares `false`, so the value on the wire is the value applied
  and it agrees with the backend rather than depending on it. `expand` has an
  effect only when no doc item refs are supplied, which is exactly the bare
  chunk-id preview in room info; that preview highlights the chunk itself rather
  than re-expanding the section around it. Previews opened from a citation
  supply refs and are unaffected.
- The execution timeline carries a tool call's arguments and result again. The
  nested detail rows were fed by `skill_tool_call` / `skill_tool_result`
  `ACTIVITY_SNAPSHOT` events emitted by the sub-agent runtime the backend
  replaced; nothing constructs one any more, so no nested row was produced at
  all and the timeline was a flat list of tool names. Retrievals now arrive as
  ordinary tool calls, so the detail comes from `TOOL_CALL_ARGS` and
  `TOOL_CALL_RESULT` and expands from the step row that already represents that
  call — one row per call rather than a row nested beneath itself, because the
  two-level call tree the nesting mirrored no longer exists. Arguments display
  the field carrying the intent when there is one (a script, executed code, a
  search query, a shell command) and the whole object otherwise; a tool that
  takes no arguments yields no block rather than an empty one, and while a call
  is still streaming its arguments are a JSON prefix, which renders as-is rather
  than being withheld until it parses. The result body is included because it is
  the only place in the chat UI a tool's failure message reaches the user at
  all: AG-UI has no way to express a failed outcome, so a search that hit its
  limit or a code execution that raised returns its message through the ordinary
  result field, indistinguishable from success. Both blocks clamp to eight lines
  with a show-more control, since a retrieval result runs to tens of thousands
  of characters and would otherwise bury every row after it; the control appears
  only when the body is measured — at the text scale it will render at — to
  overflow, and copying still takes the whole body.
- A tool call's result and its completion tick now settle on the same row. Both
  are addressed by tool-call id, where completion previously settled whichever
  step started most recently; a toolset that does not declare itself sequential
  can overlap calls, so one call's result arriving would put a check mark and an
  elapsed time on a sibling call's row that was still running. A result for a
  call the timeline never opened now settles nothing at all, rather than
  crediting whichever row happened to be last. A run that finishes having opened
  a call whose result never arrived logs it, so detail lost in transit is not
  silent.

## [0.98.0+76] - 2026-07-30

### Changed

- The `ag_ui` dependency moved to hosted `^0.3.0` (from a git ref on 0.1.0),
  which adds multimodal `UserMessage` input, fractional `timestamp` coercion,
  and `encryptedValue` snake_case parity. On the SSE path this app uses, 0.3.0
  also flushes a final unterminated event at end-of-stream, corrects WHATWG
  handling of an empty leading `data:` line and of repeated `event:` lines, and
  strips a byte-order mark only at the start of the stream rather than from
  every line.
- **Breaking (library consumers):** `LlmUserMessage.content` and the `content`
  field of `ChatFn`'s message records are now `String?`. A null means a **user**
  message whose wire content was a parts list rather than text (AG-UI returns
  null for any such message, keeping the parts on
  `UserMessage.messageContent`), or — in `ChatFn`'s records only — an
  **assistant** turn carrying neither text nor tool calls. Neither coalesces to
  `''`, which is itself a sendable message that several chat APIs reject:
  callers substitute a placeholder or reject the turn. The app itself is
  unaffected — it neither implements `ChatFn` nor reads `LlmUserMessage`.
- An activity snapshot whose `content` is not a JSON object still surfaces as a
  dropped-event tile. 0.3.0 widened `ActivitySnapshotEvent.content` to `Object?`
  and dropped the decoder's Map validation, so a payload that 0.1.0 rejected at
  the wire boundary now decodes cleanly; Soliplex stores activity content as a
  JSON object, so it has nowhere to go. The guard moved to the application seam
  to keep the tile. Without it the row would strand — a dropped
  `skill_tool_result` leaves its `skill_tool_call` at in-progress with nothing on
  screen saying why.
- A `MESSAGES_SNAPSHOT` event is now logged on arrival. It carries AG-UI's
  authoritative message list, which this client does not reconcile against, so a
  server-side prune or rewrite of history would otherwise leave a divergent view
  with no trace.
- A response body that closes cleanly part-way through an SSE event no longer
  discards the partial payload: 0.3.0's parser flushes it at end-of-stream, so
  it surfaces as a dropped-event tile. If the cut lands mid-multi-byte
  character the stream errors instead, which resume recovers from when a
  `Last-Event-ID` cursor is available.
- AG-UI messages the in-process LLM providers do not project into their text
  transcript (`DeveloperMessage`, `ActivityMessage`, `ReasoningMessage`) are now
  logged when dropped, and the conversion switches enumerate every `Message`
  subtype so a type added upstream is a compile error rather than a silent
  omission. `ReasoningMessage` is new in 0.3.0; on 0.1.0 the role did not exist,
  so such a message failed to decode and became a drop tile.
- SSE parsing now goes through AG-UI's public `SseClient` rather than a deep
  import of its private `src/sse/sse_parser.dart`, so this package depends only
  on ag_ui's semver-covered surface. Both routes reach the same parser, so the
  swap changes nothing beyond the `data:` cap described below.
- A single SSE event's `data:` is now capped at roughly 8M UTF-16 code units
  (ag_ui's default; 0.1.0 had no cap). The cap bounds **inbound** events that
  carry conversation state — a `MESSAGES_SNAPSHOT` or `TOOL_CALL_RESULT`
  echoing image data — and leaves room for roughly 6 MB of binary after base64.
  Outbound attachments travel in the request body and are unaffected.
- A stream that fails at the same point on every resume attempt now ends after
  the retry budget instead of reconnecting forever. The budget resets only when
  an attempt advances the `Last-Event-ID` cursor, so a drop that follows fresh
  progress gets a full budget while a permanently rejected event — one over the
  new `data:` cap, which the server re-sends verbatim on each resume — is
  allowed to exhaust it and surface as a resume failure carrying the parser's
  message. The cursor is an imperfect proxy for progress: a server that emits
  `id:` sparsely charges real progress against the budget, as does a drop that
  lands before the first new id.
- **Breaking (library consumers), transitively:** `soliplex_client`'s barrel
  re-exports `package:ag_ui/ag_ui.dart` (less `CancelToken`), so every ag_ui
  0.3.0 breaking change reaches anything importing it — not just the two `String?`
  types above. Notably `RunStartedEvent` and `UserMessage`'s text constructor
  are no longer `const` (`UserMessage.fromContent` still is),
  `ActivitySnapshotEvent.content` widened to `Object?`, and
  `StateDeltaEvent.delta` / `ActivityDeltaEvent.patch` narrowed to
  `List<Map<String, dynamic>>`. Library code here needed no changes for the
  `const` break; forks should expect it to reach their tests and any
  `const`-constructed events.
- A message's sources now start expanded, so each cited source's filename and
  pages are readable without opening the "N sources" section first. The header
  still collapses the section, and an individual source's transcript still
  starts collapsed.
- A room's welcome screen no longer repeats the room name above its welcome
  message — the room header already carries the name directly above it. Its
  sections (welcome message, suggestions, quizzes) are now separated only from
  one another, so a room without a welcome message no longer opens with an
  extra gap above its first section.

### Fixed

- The chat screen no longer shows the room title twice at phone and narrow web
  widths. The app bar title was repeated by an in-page header directly beneath
  it; narrow layouts now drop that header and move its controls — the
  attached-files toggle and room info — up beside the app bar title. Wide
  layouts, which have no app bar, keep the in-page header as before.
- An expanded citation's transcript no longer traps thread scrolling. The
  transcript now renders as a short, non-scrolling preview with a bottom fade,
  and a "Show full transcript" toggle lifts it into a bounded, internally
  scrollable band, so the reader opts into the inner scroll for one passage
  rather than every expanded citation swallowing the thread's scroll. The
  toggle shows a pointer cursor, a tooltip, and a hover highlight.
- The lobby's "Filter rooms" row now keeps a gutter above the room list once
  the list is scrolled, so room titles and descriptions no longer butt flush
  against the filter row and read as clipped.
- Dialogs, the mobile drawer, and the room rail's avatars now take their corner
  radius from the brand shape instead of keeping Material's rounded defaults,
  so a square brand squares them. Rail avatars previously mixed a full circle
  when unselected with a squared selected one.

## [0.97.2+75] - 2026-07-28

### Fixed

- A reply now shows every source it cited. Previously a source cited again from
  an earlier turn could be dropped, and a reply whose agent searched several
  times kept only its last batch of sources; both now render in full, and a
  thread shows the same sources live and after a reload.
- A cited source's inline figures now render even when the reply's agent
  searched several times. Previously, when a later search reused the retrieval
  slot, figures for a source found by an earlier search of the same reply were
  dropped and it rendered text-only; those figures are now preserved, live and
  after a reload.

## [0.97.1+74] - 2026-07-24

### Fixed

- The file-attachment button no longer disappears on a freshly created thread.
  A new thread's attachment support cannot be read from its history until its
  first reply arrives, and that undetermined state was being treated as
  "unsupported"; the composer now keeps the room's attachment capability in
  that window instead of hiding the button.

## [0.97.0+73] - 2026-07-24

### Changed

- A document's source link is now derived from the document URI when the
  backend provides no `source_url`, with a deployment-injected resolver
  (`standard(documentBrowserUrl: ...)`) as the fallback. A document with
  neither shows its document URI as non-clickable text.
- File attachments now appear based on the `bubble-sandbox` skill — the room's
  configured skills for room-level (admin) uploads, and a thread's AG-UI state
  for thread-level uploads — instead of an `enable_attachments` room flag the
  backend no longer sends. Attachments were effectively unreachable while gated
  on that flag.
- The lobby sort options are shortened to "None", "Recent", and "Unread".

### Fixed

- Citations now appear for agents whose sources arrive under a non-`rag` state
  namespace (such as the analysis agent). Citation extraction reads every
  citation-bearing namespace in the agent state rather than only `rag`, so a
  reply that cites sources renders its citations regardless of which retrieval
  skill produced them.

## [0.96.0+72] - 2026-07-23

### Added

- Removing a server now asks for confirmation first — on both the home-screen
  server list and the lobby sidebar's server menu — so a server and its sign-in
  session can't be dropped by a stray tap. For a signed-in server the prompt
  notes that removing also signs you out.

### Changed

- A citation's source link now comes from the backend document's `source_url`
  metadata when the backend carries it, rather than only from the
  deployment-injected resolver.
- The lobby's rooms page is more compact on phones: a room's confidentiality
  marking and quiz indicator move to their own row so the room name keeps the
  full tile width, the sort control collapses to an icon button that shares the
  search row (the labelled dropdown stays on tablet and wider viewports), and
  the selected server's name moves into the app bar. The markings row wraps
  instead of overflowing at large accessibility text sizes.
- App bar titles now left-align on every platform. Previously iOS and macOS
  (and web served to those hosts) centered the title, diverging from the app's
  left-aligned pane and room headers; titles now match those headers across
  platforms and viewport sizes.
- The insecure-connection warning ("This connection is not encrypted") makes
  Cancel the prominent (filled) action and "Connect anyway" a quieter
  danger-styled text button, so the safe choice carries the emphasis.
- In an expanded citation, the cited figures now appear above the source text
  rather than below it.

## [0.95.0+71] - 2026-07-21

### Added

- Document origin URLs (`source_url`) now render as clickable links across the
  room document listing, document filter, citations, and the
  chunk-visualization page, replacing the internal file path — which remains
  only in the document listing's metadata dialog. Where the backend does not
  yet carry `source_url` (citations, chunks), the link comes from a resolver a
  deployment injects via `standard(documentBrowserUrl: ...)`.

## [0.94.2+70] - 2026-07-21

### Added

- Room and lobby: the current server's name (or its address when unnamed) now
  shows alongside the room name in the room view header, and as a title band at
  the top of the lobby's room pane, so a user connected to several servers can
  tell which one they are viewing.
- Room info: a "View chunk" card lets you enter a chunk id and open its
  rendered page images, so a chunk can be viewed directly from an id (e.g. one
  taken from logs) rather than only by tapping a PDF citation. Expanded
  citations now also surface the chunk id and document provenance, each
  copyable.
- Tapping an inline image in chat or other markdown now opens a full-size
  pan/zoom/rotate view; SVG code blocks open the same view on tap.
- A citation's figures open in a pageable browser over all of that citation's
  figures, with previous/next chevrons, page dots, and left/right arrow-key
  navigation, instead of a single figure at a time.

### Changed

- The image and SVG preview surfaces — chunk visualization, workdir file
  preview, citation figures, and SVG previews — share a single
  pan/zoom/rotate/reset viewer, so those interactions behave consistently and
  zooming out returns to a centered fit.

## [0.94.0+68] - 2026-07-17

### Added

- `Flavor` and `FlavorTheme`: an app variant is now a declaration object
  (identity, theme, modules, boot knobs) that `Flavor.build()` lowers to a
  `ShellConfig`. `standardFlavor()` composes the standard variant for a fork to
  customize (theme, `extraModules`) before building; `standard()` is that
  flavor, lowered. `FlavorTheme` wraps the two theming paths (`.brand` /
  `.themeData`). A flavor holds live modules and builds once — a second
  `build()` throws `StateError`. See `docs/authoring-a-flavor.md`.
- Flavor authoring: `buildStandardKit` builds the standard module graph and
  its shared session state, so a fork can author its own flavor — with full
  theme and module control — using only a `soliplex_frontend` dependency.
  `standard()` now delegates through `standardFlavor` to it. See
  `docs/authoring-a-flavor.md`.
- The flavor-authoring surface is reachable from the `soliplex_frontend`
  barrel: `Flavor`, `FlavorTheme`, `standardFlavor`, the full-control theme
  types (`SoliplexColors`, `buildSoliplexThemeData`, `lightSoliplexColors`,
  `darkSoliplexColors`, `SoliplexRadii`, `soliplexTextTheme`) and the kit
  (`buildStandardKit`, `StandardKit`), so a fork needs no direct
  `soliplex_design` dependency.
- `buildStandardKit` surfaces `enableDocumentFilter` (default on) as a
  flavor knob.
- Room and lobby: a per-server status banner, chiefly an upcoming-maintenance
  warning with a live countdown, that operators post or cancel by dropping or
  deleting a static JSON file on the backend — no app rebuild. It is scoped to
  the in-context server and auto-hides once a maintenance window ends. A missing
  file or fetch error resolves silently to "no message"; a message whose
  maintenance window is malformed still shows, just without the window. The file
  location and poll interval are flavor-configurable.
- The banner starts collapsed (title + countdown + one body line) and expands on
  demand to show the server name, the maintenance window as a range in the
  viewer's local time (stacked onto two lines on narrow screens), and the full
  body. A dismiss button hides a message for the session; it returns on the next
  app start or after logging out and back in to the server.

### Changed

- `buildSoliplexThemeData` now runs the contrast check on every theme it builds
  — both the curated `BrandTheme` path and a fork's direct full-color path —
  logging a warning for any low-contrast foreground/background pair, including
  the `link` role, rather than silently shipping an illegible pairing.
- `ShellConfig.fromModules` now fails fast, throwing a clear `ArgumentError` at
  boot when a supplied `ThemeData` is missing the required `SoliplexTheme`
  extension (for example a bare `ThemeData()` instead of
  `buildSoliplexThemeData(...)`), replacing a deep crash in the first branded
  widget rendered.
- `AppIdentity` now asserts a non-empty `appName`, catching the mistake at
  construction rather than letting a blank name reach `MaterialApp.title` and
  the auth and versions surfaces.

### Removed

- The redundant `package:soliplex_frontend/flavors.dart` entrypoint. Its exports
  (`standard`, `standardFlavor`, `buildStandardKit`, `StandardKit`) now come from
  the main `soliplex_frontend` barrel; a fork importing `flavors.dart` should
  switch to `package:soliplex_frontend/soliplex_frontend.dart`.

## [0.93.1+67] - 2026-07-14

### Added

- Room: the document filter now survives a reload. On thread open the selection
  is restored from the thread's run history (the last-sent filter), so reopening
  a thread no longer drops the filter and silently searches the whole corpus. A
  filtered document that has since been deleted shows as an "Unavailable
  document" chip and is still applied, so results stay correctly scoped.

## [0.93.0+66] - 2026-07-13

### Added

- Room: a citation's cited figures now render inline as thumbnails, tapped to
  view full-size with the figure's caption, using the picture bytes the backend
  already ships in the rag state. Figures without shipped bytes are not shown
  inline; they remain viewable via the citation's source (chunk visualization)
  button.
- Lobby: an "Unread first" sort option groups a server's rooms into an Unread
  section above a Read section, each ordered by recent activity.

### Changed

- The chat "generating" placeholder and running agent step labels now animate
  with a light-sweep shimmer instead of static spinners, giving clearer
  in-progress feedback without a layout shift.
- Update route for thread-specific file uploads to stay current with
  backend release
  [v0.72.1](https://github.com/soliplex/soliplex/releases/tag/v0.72.1).
- Device-local cleanup on server removal is driven by an explicit
  `ServerManager.onServerRemoved` event instead of diffing the servers signal.
  Only a genuine removal clears a server's read state, unread-divider anchors,
  and composer drafts; a signal reset such as shell teardown no longer risks
  wiping stored state, independent of module dispose order.
- When a room or thread disappears from a server (deleted, or access removed),
  its device-local read markers and unread-divider anchors are dropped across
  users, and a deleted thread's document-filter selection is cleared. Unsent
  composer drafts are intentionally kept (they self-expire and clear on explicit
  server removal), so a transient fetch shortfall can't destroy unsent text.

### Fixed

- Cancelling or resetting an agent run while it was resuming after a tool call
  could execute the tool a second time (or repeatedly, when resetting), causing
  duplicate tool side effects. The run now stops cleanly without re-running the
  tool.
- A frontend decoding bug is no longer misreported as a backend
  malformed-response error: a run failure now classifies by its underlying
  cause, so an internal type error is surfaced and logged as internal rather
  than blamed on the server.
- A malformed chunk-visualization payload — a wrong-typed or missing
  `chunk_id`, `document_uri`, or `images_base_64` field — now surfaces as a
  non-retryable error instead of an uncaught type error, consistent with the
  HTTP transport hardening.
- A malformed backend response no longer crashes the client: a payload whose
  shape doesn't match the contract (a wrong-typed or missing field, non-UTF-8
  or undecodable JSON body) now surfaces as a non-retryable error carrying the
  underlying cause instead of an uncaught type/format error. A non-UTF-8 *error*
  body can no longer mask the HTTP status, so retry and re-auth still classify
  correctly.
- Deleting the open thread no longer writes a stale "read" marker for it on the
  way out (via dispose, or the auto-navigate to a sibling thread), so a thread
  later re-created under the same id no longer appears already-read.
- Removing a server now clears the rest of its device-local state, not just its
  read markers: the thread unread-divider anchors and unsent composer drafts are
  dropped too, on every removal path. Because server ids derive from the URL,
  re-adding the same server reused the id and could resurrect a stale divider or
  an old draft.
- Removing a server now evicts its in-memory agent runtime and tracked runs
  instead of leaking them until app exit — the runtime's timers and stream are
  disposed and any live run for the server is cancelled. Its in-memory
  document-filter selections are dropped too, so re-adding the same server (ids
  derive from the URL) starts with an empty filter.

### Security

- Composer drafts are now scoped to the signed-in user: a different user signing
  in on the same server no longer sees the previous user's unsent draft. A
  by-server draft clear also no longer over-reaches a same-host server that
  differs only by an explicit vs default port.
- On first launch after upgrade, a one-time cleanup removes device-local data
  left over from the previous storage format — orphaned read/anchor markers and
  raw-format composer drafts, plus a defunct hidden-servers key — so a former
  user's leftover plaintext no longer lingers on disk.
- Thread read markers and unread-divider anchors are now scoped to the signed-in
  user: a different user signing in on the same server no longer inherits the
  previous user's read state or "New messages" dividers. As a one-time effect of
  the storage-format change, existing thread read state resets on upgrade — every
  thread reads as unread once and dividers are recomputed from that point.
- Lobby room and server read markers are now scoped to the signed-in user, per
  server: a different user signing in on a shared device no longer inherits the
  previous user's unread state, and the multi-server lobby resolves each server's
  own signed-in user. This closes the last device-local read-state leak between
  users. As a one-time effect of the storage-format change, existing lobby
  read state resets on upgrade — every room reads as unread once.
- When a different user signs in on a server within the same app session, that
  server's in-memory session state is now torn down — the agent runtime, any
  tracked runs, in-flight and completed uploads, and document-filter selections
  — so the new user can't reattach to or observe the previous user's session.
  Servers whose identity provider issues opaque (non-JWT) access tokens are a
  known exception: they carry no per-user identity to key on, so the switch
  can't be detected for them.

## [0.92.0+65] - 2026-07-02

### Added

- Design system: `BrandTypography` now covers all 15 Material text roles (up
  from 9) — `displayLarge/Medium/Small`, `headlineLarge/Small`, and `labelLarge`
  are now built (the other six, including `headlineMedium`, already shipped) and
  each accepts a per-role `TypeScaleOverride`. A role can be
  pointed at a named font family via `TypeScaleOverride.family`
  (`BrandFontRole.{body,display,brand}`), and a fourth `brandFamily` font is
  available — it renders the app/brand name in the auth and lobby headers, read
  through `context.brandFont` / `context.brandNameOn`.
- Design system: `BrandTint` and `TintSource` are re-exported from
  `soliplex_frontend`, so a facade-only consumer can build
  `BrandTheme(tint: ...)` without depending on `soliplex_design` directly.
- Chat: messages now show a muted timestamp caption, and a centered day
  divider marks each calendar-day group in the transcript. Both use the
  viewer's local zone and stay correct across DST.
- Chat: the transcript is selectable across message bubbles — one drag spans
  user, assistant, error, and tool-output tiles at once.
- Room: the rooms rail clusters unread rooms at the top — the selected room is
  pinned first, then unread rooms newest-first, a divider, then read rooms
  newest-first, then idle rooms alphabetically — so a freshly-added server's
  backlog no longer reads as a wall of unread noise.
- Room/Lobby: read markers now cascade down a server → room → thread hierarchy.
  Each unread check floors an item's read state under its ancestors — a room
  reads as read when its activity is at or before the later of its own marker
  and its server's, and a thread under the later of its own, its room's, and its
  server's — so a single higher-level marker can clear every dot beneath it with
  no per-item write. Server-level markers persist per-device alongside the
  existing room and thread markers. Note: activating the hierarchy re-interprets
  markers you already have, so some threads may show as read on upgrade with no
  action on your part — the rule can only clear an unread dot, never light one.
- Room/Lobby: you can now mark a thread, a room, or a whole server read on
  demand — "Mark as read" in the thread tile menu, a long-press (touch) or
  right-click (desktop) "Mark as read" on the rooms-rail circle and on the lobby
  room cards, and "Mark all as read" in the server tile menu. Thanks to the
  read-up hierarchy above, marking a room read also reads all its threads, and
  marking a server read reads every room and thread on it — loaded or not — with
  a single marker write and no per-item fan-out.

### Changed

- Chat: a message's timestamp now comes from the backend's authoritative time
  — the AG-UI event timestamp, falling back to the run's server `created` —
  instead of the device clock, and is absent until that time is known (e.g. an
  optimistic user echo fills in on replay). Client-only tiles (cancellation,
  loading, in-flight streaming, locally executed tool results) carry a UTC
  client time.
- Design system: the label type scale is now strictly ordered at 12 / 14 / 16
  (`labelSmall` / `labelMedium` / `labelLarge`). `labelLarge` is built at 16 and
  drives interactive component text (buttons, chips, tabs, segmented controls),
  which previously fell through to Material's 14 pt default. `labelMedium` moves
  to 14 for incidental labels (badges, counters, dividers, filter indicators);
  prominent labels — the connect-flow rail, room-info section headers, and the
  classification badge — are pinned to `labelLarge` so they stay at 16.

### Fixed

- Room/Lobby: removing a server now clears its per-device read markers (server,
  room, and thread), so re-adding the same server no longer shows its rooms and
  threads as already read. Markers are keyed by a URL-derived server id, which a
  re-added server reuses, so a removed server's markers would otherwise floor
  the fresh one.
- Chat history: a malformed or out-of-range backend timestamp no longer aborts
  loading a thread's history or hangs an in-flight run; the affected message
  simply carries no timestamp. Naive (offset-less) backend timestamps are now
  read as UTC instead of the device's local zone, fixing an off-by-hours error.
- Consent notice: the full notice can now be selected and copied in one drag.
  The prose renderer no longer builds each markdown block as an isolated
  selectable, so a selection spans every paragraph and list at once.
- Room: the sidebar create-thread button is now labelled "New" instead of
  "New Thread".
- Room: the on-screen keyboard no longer hides the most recent message. When
  the keyboard opens while the conversation is resting at the bottom, or still
  parked on a just-sent question pinned to the top whose reply runs past the
  fold, the message list scrolls to the end of the latest reply so it stays
  visible above the input bar. The trigger is the viewport shrinking (any
  near-bottom reflow), not a platform check, so desktop — which has no software
  keyboard — is unaffected.
- Room and lobby: content now clears the device safe areas on mobile — the chat
  composer sits above the home indicator, and the wide room layout's rail and
  sidebar headers clear the status bar and side notches.
- Lobby: long room names and descriptions in the list view, and long server
  addresses in the sidebar, now ellipsize instead of overflowing their tiles on
  narrow screens.
- Quiz: the Submit/Next action bar is pinned in a footer below the scrolling
  question, so the on-screen keyboard can no longer push it off-screen during
  free-text answers.
- Diagnostics: long monospace values in the network inspector — the JSON tree
  root and the key/value and header cells (URLs, tokens, cookies) — now scroll
  horizontally instead of clipping.

## [0.91.0+64] - 2026-06-25

### Added

- Design system: `BrandTheme` is the public theme-customization contract — a
  constructor ladder (`soliplex()` / `fromSeed(...)` / `fromAccents(...)`), a
  `BrandColorScheme` of seven required roles plus optional status and on-color
  slots, `BrandTypography` + `TypeScaleOverride`, and `BrandShape`. A fork
  customizes color, type, and shape through it and depends only on the
  `soliplex_frontend` barrel, which re-exports the façade, `AppIdentity`, and
  `FontResolver`.
- Design system: app identity is now split from the visual theme. `AppIdentity`
  (app name + logos) and `BrandTheme` vary independently; `standard()` takes
  `identity`, `theme`, and a `fontResolver`, defaulting to the shipped Soliplex
  look.
- Design system: `FontResolver` injection seam with a dependency-free
  `BundledFontResolver` that defers to native asset fonts.
- Design system: `BrandColorScheme` exposes `link`, `error`/`onError`, and the
  soft status-surface roles (`errorContainer`/`successContainer` and their
  on-colors), plus `warningContainer`/`infoContainer` — so a fork can rebrand
  all four status pills (`SoliplexBadge` / `SoliplexChip`) alongside the base
  palette.
- Design system: `BrandTint` (`TintSource none|surface|primary` + strength), an
  opt-in axis that tints auto-derived on-colors toward the surface or
  brand-primary hue. Default is `none`, so the shipped look is unchanged.

### Changed

- Design system: derived on-colors resolve through a WCAG-aware `readableOn`
  cascade (softest-first near-black/near-white, falling through to pure
  black/white only when a mid-tone surface would drop below AA), so
  auto-filled on-colors stay AA-legible while reading easier than pure
  black/white. `BrandTheme.soliplex()` lowers byte-for-byte to the previous
  Soliplex palette, so the shipped look is unchanged.
- Design system: corner radii and status colors now route through the active
  brand theme rather than fixed internal tokens.
- Design system (**breaking**): consumer forks migrate
  `SoliplexBranding(accentLight, accentDark, ...)` to `AppIdentity(...)` +
  `BrandTheme.fromAccents(...)`, and `SymbolicColors` moves from `ColorScheme`
  to `BuildContext` (`colorScheme.danger` becomes `context.danger`).

### Fixed

- Design system: brand-supplied on-colors are used verbatim; a pair below the
  WCAG AA 4.5:1 threshold is reported through `soliplex_logging` (naming the
  brightness) instead of tripping a debug-only assert, so the contract holds in
  release builds. The `link` role is checked against the background only when a
  fork sets it, so overriding just the background no longer flags the default
  link.

## [0.90.3+63] - 2026-06-24

### Changed

- Logging: auth, room, and shared modules now log through `soliplex_logging`
  instead of `debugPrint`, carrying error and stack-trace detail. The app
  registers a console and a stdout sink at startup, holding release builds to
  warnings and debug builds to info.

### Fixed

- Room: deleting a thread that no longer exists server-side no longer traps the
  user in the Delete dialog. A 404 is now treated as success (DELETE is
  idempotent — the thread is already gone), so the dialog closes and the stale
  entry is removed from the sidebar. Other failures still surface in the dialog.

## [0.90.2+62] - 2026-06-22

### Added

- Design system: themes are now customizable through a public `BrandTheme`
  contract — a per-brightness `BrandColorScheme` (seven core roles plus optional
  status *signal* colors, the `error`/destructive role, the four status banner
  surfaces (error/success/warning/info containers), and `link`),
  `BrandTypography` (font families via a pluggable `FontResolver` seam, plus
  per-role type-scale deltas), `BrandShape` corner radii, and an opt-in
  `BrandTint` on-color tint — lowered to `ThemeData` by `lowerBrandTheme`. A
  flavor passes a `BrandTheme` and an `AppIdentity` to `standard()`. An unset
  role falls back to the base palette; unspecified on-colors get a soft
  near-black/near-white foreground (a cascade that escalates to pure black/white
  only when a mid-tone surface needs it to stay AA-legible), which a brand can
  optionally tint toward the surface or primary hue via `BrandTint`. An
  explicitly-set on-color is used as-is, and a sub-AA pair (the on-color pairs,
  `foreground`/`background`, and `link` against the background), or muted text
  below 3:1, is logged as a warning. `BrandTheme.soliplex()` lowers byte-for-byte
  to today's palette, and the app's rendered screens are unchanged.
- Room: threads now show a "New messages" divider at the first unread message
  and auto-scroll to it on open. Read state is tracked per-device, by message
  id; there is no server-side read state or unread count.

### Changed

- Design system (**breaking for whitelabel forks**): `SoliplexBranding` is
  replaced by `AppIdentity` (app name + logos) plus `BrandTheme` (visual
  theme); `standard()` now takes `identity:` + `theme:` instead of
  `branding:`. The `SymbolicColors` status accessors moved from `ColorScheme`
  to `BuildContext` (`colorScheme.danger` → `context.danger`), and app corner
  radii now read `context.radii` so a `BrandShape` override reaches them.
- Design system: the `info` and `warning` filled status pills
  (`SoliplexBadge`/`SoliplexChip`) now read the new
  `infoContainer`/`warningContainer` token pairs — a soft container surface with
  an AA-legible on-color, matching the existing `danger`/`success` pills —
  instead of tinting the signal color at 15% alpha. This restyles those two pill
  variants (visible in the component gallery); no app screen uses the
  `info`/`warning` intents, so shipped screens are unaffected.
- Room: a room now keeps its unread dot while any of its threads is unread,
  instead of clearing the moment the room is opened. Read state stays
  per-device; the room marker is derived from thread-read state.
- Auth: the consent agreement is now toggled by tapping anywhere on its row,
  not just the checkbox, giving it a full-width tap target.
- Auth: the consent notice terms are now selectable, so users can copy the
  text they're agreeing to.

## [0.90.1+61] - 2026-06-17

### Changed

- Auth: the pre-sign-in consent notice body now renders as markdown
  (paragraphs, lists, emphasis, and external links) instead of literal text.
  Flavors can structure the notice; the body is treated as trusted,
  flavor-provided input.

## [0.90.0+60] - 2026-06-16

### Added

- Lobby: an unread dot on each room card when the room has activity newer than
  the last time the user opened it. Read state is tracked per-device; there is
  no server-side read state or unread count.
- Room: workdir file image previews are now zoomable and rotatable, with a
  reset-to-original control that appears while zoomed. Zoom/rotate now share a
  single viewer with the citation chunk visualization.
- Diagnostics: the network inspector gains a category filter
  (LLM / Auth / System) and can deep-link straight to a single run's HTTP
  exchanges.

### Changed

- Auth/Quiz: widened the centered form/content column from 400 to 600 on
  wide viewports so server URLs, the server list, and quiz content have more
  room. The width is now a single shared constant (`formColumnMaxWidth`).
  Narrower viewports are unaffected — the column still fills the available
  width.
- Auth: the connect-flow rail now scrolls to keep the active step centered as
  the flow advances. Early and final steps that can't be centered stay pinned
  to the start/end.
- Diagnostics: the network inspector is redesigned — expandable HTTP exchange
  tiles with one de-duplicated detail view (replacing the separate run-detail
  page) under the branded top bar.
- Room info: redesigned with a branded header and Server/Room section cards;
  the room-info and documents actions now live in the header's top-right.
- Versions/about screens now use the branded top bar.

### Fixed

- Room: image previews can be zoomed with a trackpad two-finger scroll, not
  only mouse wheel and pinch (`InteractiveViewer.trackpadScrollCausesScale`).
  Zoom is sized to the image's exact aspect ratio for every format, so scaling
  no longer magnifies surrounding whitespace.
- Lobby: a room's "last activity" now reflects the user's most recent run in
  that room (served by the backend stats API), not the newest thread's
  creation time — so a long-lived thread used minutes ago no longer reads as
  stale. Activity loads in one batched request per server.
- Room rail: a permission-denied (403) room list shows a distinct,
  non-retryable lock affordance instead of a generic "try again" error, and an
  expired session during the rail's room or identity fetch redirects to login
  rather than flashing an error.
- Room rail: the account menu's signed-in identity resolves more robustly —
  whitespace-only profile fields are ignored, a malformed claim no longer
  discards its valid siblings, and an email standing in for a missing name no
  longer renders twice.
- Lobby: server tiles no longer show an auth status dot for no-auth servers.

## [0.89.0+59] - 2026-06-12

### Added

- Auth: redesigned the onboarding/connect flow to the mockup — a persistent
  branded top bar (`HomeShellHeader`: logo, app name, version, and an
  about/versions action) wrapping a width-capped content column, a
  `ConnectFlowRail` breadcrumb that mirrors the connect state machine,
  connect-flow bodies reshaped per state, and the same top bar on the OAuth
  callback and server-list screens.
- Design: re-export `ClassificationTheme` and `ClassificationLevel` from the
  public API so adopters can configure classification without a direct
  `soliplex_design` dependency.
- Lobby: branded header in the server sidebar (logo, app name, and version),
  sourced from the flavor's `SoliplexBranding`.
- Lobby: account block in the sidebar footer showing the selected server's
  signed-in identity (avatar, name, and email), with a ⋮ menu that collapses
  the Network Inspector and Versions actions.
- Lobby: an auth-status dot on each sidebar server tile — signed in, signed
  out/expired, or no authentication required.
- Lobby: sort rooms by recent activity (a dropdown beside the view toggle),
  grouping them under "Today"/"Yesterday"/… section headers, and show each
  room's most-recent-thread time as a relative label ("3h ago") fronted by a
  muted clock icon on its card.

### Changed

- Lobby: select a single server in the sidebar to view its rooms, replacing the
  multi-server show/hide model; the last selection persists across launches,
  and server actions (Sign in / Log out / Remove) live in a per-tile ⋮ menu
  rather than a separate server-list screen.
- Lobby: switch the two-pane layout at the desktop breakpoint (840) instead of
  a hardcoded width.
- Auth: the insecure-connection screen reads as a warning rather than an error
  (it doesn't block "Connect anyway"); free-standing body text is themed
  through `textTheme`.
- Room: hide the document filter button in rooms with no filterable documents.
- Bumped `go_router` to 17.3.0.

### Fixed

- Auth: persist the last-connected backend URL after a web OIDC sign-in, so the
  empty home screen prefills it the same way it does after a native sign-in.
- Lobby: adding and signing in to a new server now selects that server on
  return, instead of restoring the previously viewed one. The connected server
  is persisted as the active selection at each connect-success point.
- Lobby: a signed-out or inactivity-timed-out server keeps an inline "Sign in"
  panel instead of blanking the content pane; show a loading indicator while
  the persisted selection resolves on launch.
- Lobby: align list-card gutters and spacing to the design mockup, give grid
  cards equal height with a pinned footer, and match list-card title/subtitle
  styles to the grid card.
- Lobby: keep the sidebar's brand header and account bar clear of the status
  bar, notch, and home indicator by wrapping the two-pane body and the drawer
  in a safe area.
- Lobby: surface a failed server log-out as a persistent per-tile error menu
  (Try again / Show error detail / Remove server) instead of a transient
  message, so the preserved local session stays visible and a server whose IdP
  log-out keeps failing can still be removed.
- Design: scale the `SoliplexGlow` halo with its child so the brand mark reads
  correctly at any size.
- Design: round `SegmentedButton` to the `md` radius (the lobby view-mode and
  diagnostics stream toggles) instead of Material's full-pill default.
- soliplex_client: pin the `ag_ui` git dependency to a fixed ref for
  deterministic resolution; a floating HEAD pulled an incompatible release that
  broke web builds.
- Room: render document and thread timestamps in the viewer's local time zone.
  Backend timestamps are UTC, so the document card's date and time showed the
  wrong time-of-day, and a week-old thread's date could be off by one, for any
  viewer not in UTC.

## [0.88.0+58] - 2026-06-03

### Added

- Design: configurable `ClassificationTheme` with classification resolution
  logic, a `ClassificationBadge` component, and a `Pill` primitive shared with
  the badge family.
- Lobby: show a classification marking on room cards.

### Changed

- Upgraded within-constraint dependencies: `flutter_appauth` 12.0.1,
  `objective_c` 9.4.1, `json_annotation` 4.12.0, `url_launcher_android` 6.3.30,
  `vector_graphics` 1.2.2, `hooks` 2.0.1, `code_assets` 1.2.1.

## [0.87.2+57] - 2026-06-01

### Added

- Lobby: filter rooms by name, list/grid view toggle, and per-server
  show/hide of rooms via a sidebar eye toggle.
- Design: `SoliplexButton.text` alignment axis; `SoliplexInput` `focusNode`
  and `readOnly` passthroughs.

### Changed

- Adopted the `soliplex_design` component library across room (composer,
  dialogs, document picker, room-info cards, thread sidebar), quiz, and
  diagnostics.

### Fixed

- Room: cap chat-input growth to prevent layout overflow.
- Room: show the citation source URL at the top of the expanded view.
- Room: offer sign-in instead of retry on auth errors.
- Room: launch markdown links on tap.

## [0.87.1+56] - 2026-05-29

### Added

- Inactivity auto-logout: `InactivityMonitor` with warning and grace timers,
  an `InactivityDialog` mm:ss countdown, and `InactivityConfig` threaded
  through the shell; re-auth forces `prompt=login`.
- Design component library: `SoliplexButton`, `SoliplexBadge`, `SoliplexChip`,
  `SoliplexInput`, `SoliplexDropdown`, `SoliplexDatePicker`,
  `SoliplexTimePicker`, with a gallery example app and golden coverage.
  `SoliplexButton` gains trailing-icon support.

### Changed

- The shell is bootable without the auth module.
- Adopted `SoliplexButton` across the lobby and auth UI.
- Bumped `signals` to 6.3.1 and `flutter_secure_storage` to 10.3.0; pinned the
  `ag_ui` dependency to upstream in one place; pinned CI Flutter to 3.38.7.

### Fixed

- Auth: send `prompt` and `return_to` as encoded query params on web.
- Design: wrap input helper/error text instead of truncating; keep the loading
  spinner square in tight slots.

## [0.87.0+55] - 2026-05-26

### Added

- Auth failure taxonomy: `AuthFailureKind`, `describeAuthFailure`, and OAuth
  web-callback error-code mapping to user-facing copy.
- Branding: `SoliplexGlow` radial backplate, brand-accent palette derivation,
  and a `SoliplexBranding` API with `BrandLogo`.

### Changed

- Extracted the `soliplex_design` workspace package; split `ShellConfig` into
  light/dark themes wired to branding; moved markdown theming and the dark
  theme into the design layer; centralized monospace font resolution.

## [0.86.2+54] - 2026-05-22

### Fixed

- Comprehensive `AuthException` funneling across room, lobby, and auth (thread
  list/history/metadata fetches, `createThread`, `SessionSpawner`, token
  refresh, and upload-list refresh).
- Auth: wait for IdP confirmation before clearing the local session; wire
  `id_token` through the web callback; skip OIDC discovery on native logout.
- Lobby: refetch on session recovery rather than on token rotation.

## [0.86.1+53] - 2026-05-21

### Added

- Return-to-after-auth: route guard stashes the return-to target,
  `ConnectFlow`/`HomeScreen` forward it, and `PreAuthState` carries
  `frontendReturnTo` with a 30-minute TTL.
- Composer-draft persistence across auth redirects.
- Per-server route guard via `connectionRevision`; `ExpiredSession` state that
  preserves tokens across auth failures; `PermissionDeniedException` (401/403
  split); reactive cancellation on `auth.session` transitions; inline
  "sign in again" affordance for expired servers.
- Workdir preview for text, code, markdown, SVG, JSON, CSV, and HTML with
  swipe navigation.

### Changed

- Raised the token refresh threshold to 5 minutes.

## [0.86.0+52] - 2026-05-19

### Added

- Markdown image support: data-URI decoder, broken-image placeholder, and a
  source toggle for broken data-URI images.
- Preview previewable artifacts on row tap.

### Changed

- Renamed `design_handoff/` to `design_system/`; adopted design tokens across
  room, quiz, auth, lobby, and diagnostics; codified design hard rules and the
  accessor cheat sheet in `CLAUDE.md`.

### Fixed

- Isolate corrupt page images in chunk visualization.
- Diagnostics: remove force-unwraps in HTTP event readers; guard SSE parsing
  against a missing stream-end body.

## [0.85.5+51] - 2026-05-17

### Added

- Web file uploads: `WebXhrHttpClient` (FormData/XHR), a JS-interop folder
  picker, and web blob plumbing through to the API.
- User-facing cancel of in-flight or queued uploads; a single global FIFO
  upload queue; per-file progress reporting; folder pick that walks a chosen
  directory; friendlier error messages for many failure modes.
- Streaming multipart encoder, `Stream<List<int>>` request bodies, and a
  `CancelToken` on the one-shot `request()` interface.

## [0.85.4+50] - 2026-05-14

### Changed

- Renamed `ActivityType` to `RunPhase`.

### Fixed

- Nested activity rows: apply `ACTIVITY_DELTA` patches so nested activities
  update and complete; decode `skill_tool_result`; keep the execution bubble
  after reload for trailing tool-yield runs; carry `skill_tool_call` args
  across the AG-UI replace boundary; resolve the phantom-row regression;
  isolate an absorbed `ExecutionTracker` from the session-owned signal.

## [0.85.3+49] - 2026-05-11

### Added

- In-app preview of workdir image artifacts; copy buttons for citations.

### Changed

- Per-row copy beside the citation chevron; `CopyButton` idle-icon override;
  bumped `flutter_svg` 2.3.0, `flutter_secure_storage` 10.1.0, `go_router`
  17.2.3.

### Fixed

- Room: stop leaking raw exceptions (distinct 404 branch); lift preview error
  UI out of `InteractiveViewer`.

## [0.85.2+48] - 2026-05-08

### Added

- Dropped-event tiles: render undecodable or replay-failed AG-UI events as
  low-emphasis tiles; synthesize a no-response reply tile and clear the stuck
  thinking spinner via a `NoResponseTile` sealed `ChatMessage`.

### Fixed

- Harden the AG-UI envelope against shape drift and surface history-replay
  drift to the UI; close subscription and drain leaks on resume; terminal-state
  hardening; surface empty-thinking failed runs as an `ErrorMessage`.

## [0.85.1+47] - 2026-05-06

### Added

- Workdir files: `WorkdirFile` model and `getRunWorkdirFiles`, file listing and
  downloads in chat tiles, a `WorkdirFilesSection` widget, an authenticated
  bytes download path, and inline tap feedback with a tooltip.

### Fixed

- Switch downloads to `file_picker` so cancel actually cancels; use a save
  dialog on native platforms; grant the macOS write entitlement for
  user-selected files.

## [0.85.0+46] - 2026-05-04

### Added

- SSE resume: cancel-aware backoff, an in-flight reconnect banner, reconnect
  status mirroring, and friendly resume-failure copy; gate the Stop button
  during the orchestrator's idle window.

### Fixed

- Route `CancelledException` to `CancelledState`; honor cancel during
  tool-yield resume; clamp post-jitter backoff; cancel the underlying timer in
  `raceBackoff`.

## [0.84.1+45] - 2026-05-01

### Added

- Versions page and `AppRoutes` constants.
- GenUI foundation: `Surface` + `StateProjection` + `StateBus`, a reactive
  `agentState` signal on `AgentSession`, `HumanApproval`/`ToolApproval`
  extensions, `ToolCallsExtension`, a thread-tile spinner while running,
  `SessionCoordinator` + `StatefulSessionExtension`, and an `AppModule`
  lifecycle replacing `ModuleContribution`.

### Fixed

- Stop stacking approval dialogs; guard disposed sessions; propagate async
  dispose through `ShellConfig`.

## [0.84.0+44] - 2026-04-23

### Added

- Persist per-message expansion state across rebuilds.

### Changed

- Support haiku.rag 0.40 and 0.42 RAG state in one client; harden RAG snapshot
  parsing.

## [0.83.2+43] - 2026-04-21

### Added

- Unified `ExecutionTimeline` with nested activities and source preview;
  hydrate `ExecutionTracker`s from historical runs on thread reload; persist
  `ActivitySnapshotEvent`s on `Conversation`; typed `SkillToolCallActivity`
  view; an `ActivityLog` widget.

## [0.83.1+42] - 2026-04-20

### Added

- Inline upload event pills above the composer; GET list endpoints for rooms
  and threads; a `FileUpload` domain model; merged the server list into
  `UploadTracker` via a shared registry; a Dockerfile and nginx config.

### Fixed

- Surface silent upload failures; correct the thread-list GET path; refresh on
  room entry and thread selection.

## [0.83.0+41] - 2026-04-16

### Added

- `ConcurrencyLimitingHttpClient` decorator wired into the agent stack;
  `NetworkInspector` concurrency-wait events and a summary panel; handle new
  ag_ui reasoning and activity events.

## [0.82.8+40] - 2026-04-14

### Added

- LaTeX math rendering in markdown; a copy button on the execution thinking
  block header.

### Fixed

- Scope `MessageTimeline` state per thread; update the sidebar locally on
  thread create/delete/spawn; tighten rename validation.

## [0.82.7+39] - 2026-04-11

### Fixed

- Add `NSPhotoLibraryUsageDescription` to the iOS `Info.plist`.

## [0.82.7+38] - 2026-04-10

### Added

- File upload: `UploadTracker`, `uploadFileToRoom`/`uploadFileToThread` API,
  buffered multipart encoding, a paperclip attach button, a consolidated file
  indicator, and a room-info upload card; added `file_picker` and `mime`.

### Changed

- CI runs package tests with a unified coverage script; replaced the
  `HaikuRagChat` schema with `Rag`.

## [0.82.6+37] - 2026-04-09

### Changed

- Re-enabled document filtering with chunk-id-based deduplication.

## [0.82.5+36] - 2026-04-09

### Added

- Thread rename/delete: an overflow menu on `ThreadTile`, rename/delete
  dialogs, `RoomState`/`ThreadListState` mutations, and an
  `updateThreadMetadata` API method.

### Fixed

- Harden thread operations against backend edge cases.

## [0.82.4+35] - 2026-04-08

### Added

- Quiz module: quiz screen/module/flavor registration, start/question/results
  widgets, multiple-choice and free-text input, a signal-based session
  controller, deep-linkable quiz URLs, and entry points in room info, the
  lobby card, the welcome screen, and the sidebar.

### Fixed

- Gate the document-filter UI behind the `enableDocumentFilter` flag; refresh
  thread names on navigation and add pull-to-refresh.

## [0.82.3+34] - 2026-04-08

### Added

- Document filtering for RAG searches, with collapsible document chips.

### Fixed

- AG-UI event handling (equality, error recovery, `ActivitySnapshot`); prevent
  the Enter key from sending during an active session.

## [0.82.2+33] - 2026-04-06

### Fixed

- Reverted `very_good_analysis` and `test` bumps for Flutter 3.38.4
  compatibility.

## [0.82.1+32] - 2026-04-06

### Fixed

- Differentiate user and assistant message bubbles; fully populate
  `ColorScheme` from `SoliplexColors`.

## [0.82.0+31] - 2026-04-03

### Added

- Design-system tokens: `SoliplexColors`, spacing/radii/breakpoints, a
  typography builder with platform-specific monospace, a `SymbolicColors`
  extension, a `SoliplexTheme` extension, a `soliplexLightTheme` builder, and a
  barrel export.
- An "Add Server" button on the lobby sidebar; server URL in the room-info
  screen.

### Changed

- Decouple session concurrency from bridge concurrency; replace
  `HttpStatusColors` with `SymbolicColors`.

### Fixed

- Preserve AG-UI state across threads, failures, and session restores; fix a
  chunk-visualization crash spanning multiple pages and allow Esc/barrier
  dismiss; show full attempted URLs in connection errors.

## [0.80.1+30] - 2026-04-02

### Added

- Citations UI: a source-references resolver and adaptive chunk visualization
  (dialog on desktop, full page on mobile).
- Room-info screen with full feature display and navigation; a `RoomSkill`
  model; file-type icon utilities; exposed `toolRegistryResolver`.

### Changed

- Ported the `soliplex_agent` packages into the workspace monorepo.

### Fixed

- Extract citations during live runs, not just history replay; preserve
  expand state on scroll; eliminate whitespace on zoom.

## [0.80.0+29] - 2026-03-31

### Changed

- Bumped `flutter_secure_storage` to 10.0.0 and `shared_preferences` to 2.5.5.

### Fixed

- iOS code signing; public `ConsentNotice` export.

## [0.80.0+28] - 2026-03-30

- Baseline release. Earlier history predates this changelog.
