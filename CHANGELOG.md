# Changes

## Unreleased

- **Windows: the widget no longer uses CPU while idle** (sync checks and list refreshes only do work when something
  changed). Changes from your phone still arrive within ~12 s, and edits made by other programs still show within a
  second or two.

Code: `Get-LocalSignature` / `Test-IdleCycle` / `Invoke-SyncRequest` and `Save-SyncState` (writes only a changed state)
in `desktop/sync-core.ps1`; `Start-ListsWatch` / `Test-FilesLook` in `desktop/widget.ps1`. Tests: "Idle cycles" in
`desktop/tests/sync-core.tests.ps1`, the widget's self-check (the lists folder watcher).

## 1.2.7

**Your AI can rename, reorder, delete and restore lists** (Connect Claude / Connect ChatGPT, through your sync
service). Three new tools: `update_list` (rename a list, or move it to the top, the bottom or after another list; same
id, tasks and sharing, and your computers rename its file and `.order`), `delete_list` (the whole list with all its
tasks, done ones too, into *Recently deleted* for 30 days, as *Delete list* in the apps does: nothing is erased) and
`restore_list` (back with its tasks, id and place, under a new name if another list took its name meanwhile).
`get_lists` and `list_tasks` with status `deleted` show the deleted lists. A deleted list counts as 5 of the 25 deletes
the connector may make an hour, and your last list is never deleted. A list you share disappears for the people you
share it with while it is deleted and comes back for them when it is restored (the sharing is never changed). Claude
Desktop (Connect Claude Desktop) does not get these three: on the computer it never renames or removes a list file.

- **Windows: deleted lists are in Recently deleted** (Settings › Your lists), above the tasks, each with *Restore*.
  With sync: every list deleted on any device (by the AI too); Restore brings it back everywhere. Without sync: the
  lists deleted in the app; Restore moves the file back from `lists\.trash` into its old place.
- **A list restored on another device comes back as its file was** on Windows, Linux and macOS: from its copy in
  `lists/.trash`, headings and notes between the tasks included, instead of from its tasks alone. That copy is then
  renamed `*.restored`, so the restored list's file vanishing later is never taken for a delete made on purpose.
- Windows: Recently deleted no longer lists a task of a deleted list on its own (it comes back with its list, as on
  the phone).

Code: `worker/src/mcp.js` (the tools; `LIST_TOOLS` are left out of `LOCAL_TOOLS`), `worker/src/connector.js`
(`LIST_DELETE_COST`), `Get-TrashedListText` / `trashedListText` in `desktop/sync-core.ps1` / `local/engine.mjs`,
`Get-DeletedLists` / `Restore-DeletedList` in `desktop/widget.ps1`, `Read-RecentlyDeleted` (sync-core.ps1, shared by the
widget and `mcp-core.ps1`). Tests: `connector.test.js` ("managing lists"), four new `plan` cases in
`shared/fixtures/engine.json` (both engines), the widget's self-check (`LIST RESTORE OK`; `LIST SYNC RESTORE OK` with
a sync service), `claude-desktop.test.js`.

## 1.2.6

**Five languages: English, Georgian (ქართული), French, Spanish and German.** Every app speaks them: the phone app,
the Windows app, the Linux/macOS window, the invite page of a shared list, and the notifications (reminders, the daily
summary, the test notification). Each app follows the language of its device on first start (English when it is none
of these) and has a **Language** choice in Settings › General that overrides it; switching takes effect at once,
nothing to reinstall. Weekdays, months and "Today" / "Overdue" / "Next 3 days" are in that language too (from the
system's own names: Intl, and .NET's culture data on Windows). Never translated: your tasks, notes and list names, the
list format, the AI connector and the instructions for an AI app, command-line output and logs.

- Notifications from your sync service come in the language of your phone: it saves it as a synced setting (`lang`)
  when notifications are on and its language changes; a shared list used in the browser gets reminders in the
  language of that browser (stored with its subscription, migration `0005_lang.sql`). The sync service must be
  updated for this; until then reminders stay English.
- Deadlines are still typed as before (`fri 14:00`, `25 oct`, `+3`, `25.10`, `14:00`); the hints show the forms that
  work in every language.
- Messages that come from elsewhere are shown in the app's language where the app knows them: the sync service's
  errors (a wrong pairing code, a revoked share), and on Windows and in the Linux/macOS window the sync, update and
  Claude Desktop messages. The command line and the logs stay English.
- Georgian text renders on Windows also without the bundled font (Sylfaen is now in the fallback); a browser without
  Georgian date data (some WebViews) gets the weekday and month names from the language file. A Settings row keeps
  its name whole and shortens its value instead (the Georgian and German names run long).
- The Windows self-check (also run by setup on every install and update) stays in English whatever Windows' language,
  and at its end draws every view in each language; the browser checks run in English.
- For developers: one file per language, `worker/public/js/lang/<code>.js` (plain JSON inside, so Windows PowerShell
  reads the same files), `js/i18n.js` and `desktop/i18n.ps1`; `worker/test/node/i18n.test.js` checks that every
  language has exactly English's keys, placeholders and bold parts, that every key the code uses exists, and that no
  English is left in the main UI files ([CONTRIBUTING.md](CONTRIBUTING.md#words-and-languages)).

**A task you close on the phone waits for its strike-through.** Marking a task done, failed or abandoned in the
phone app keeps its row in place while the line draws and for a beat after, then the row fades out into Completed;
change it back meanwhile and it never moves. With "reduce motion" on, or when the change comes from sync, it moves
at once as before. The change itself is saved and synced at once. (For Today still drops the task straight away.)

**Status changes animate.** On the phone app (and the Linux/macOS window), a status you set on this device plays a
quick, subtle change (about 200 ms): the status icon pops into its new look, and marking a task done draws the
strike-through across its text from left to right; going back to open fades the text in. Nothing animates on first
paint or for tasks that arrive from sync, and nothing with "reduce motion" on. The Windows app does not animate this
(its strike-through is a text decoration, which cannot be drawn partway).

**A tap on a deadline reminder opens its task.** The 15-minutes-before and at-the-time notifications now open the
app on the list that holds the task, scrolled to it and highlighted for a moment: on the phone (the app comes to
the front, or starts on the task), in the Windows app (also from the tray), and in the Linux app (where the
notifier reports clicks: notify-send 0.8 or later; macOS notifications cannot). A task moved to another list
meanwhile is found in its new list; one that was deleted just opens the app, with no error. The daily summary
still just opens the app. The push payload carries the task id (`task`), so the Worker must be updated for phones.

**For Today.** A new entry at the top of the lists menu, on the phone app (and the Linux/macOS window) and in the
Windows app, shows the open tasks (to do, in progress, blocked) of **every** list that are overdue, due today or due in
the next 3 days, in the order of their deadlines (a task with a time before one without, within a day), under
*Overdue*, *Today* and *Next 3 days*. Each row names its list; tapping the name (or *Show in list* in the task's
menu) opens the task in its list. Status, text, deadline, notes and delete work there exactly as in the list itself
and sync the same way. The rules are shared by both sides (`forToday` / `Get-ForToday`, `shared/fixtures/today.json`).

**Windows install line that antivirus does not block.** The one-liner is now just `irm …/setup.ps1 | iex`, pasted
into PowerShell (README, docs/setup.md, the invite page, setup's own hints). The old form started a second
PowerShell with `-ExecutionPolicy Bypass -Command "irm … | iex"`, a pattern antivirus and Windows security rules
block as a download-and-run trick (*Program 'powershell.exe' failed to run: Access is denied*). Setup now allows
scripts for its own process only, and when pasted into a window it stops with an error instead of closing that
window, so the reason stays readable. The one-liner also installs the newest release with that release's own setup:
`main`'s setup could be ahead of the release (it expected `claude-desktop.ps1`, which 1.2.5 does not have) and
stopped every new install with *Cannot find path … claude-desktop.ps1*.

**Connecting an AI takes fewer steps** ([docs/ai.md](docs/ai.md)). **Settings › Use with AI** now shows the best way
for you first: with sync, *Connect Claude* and *Connect ChatGPT*; without sync, *Connect Claude Desktop*.

- **Connect Claude / Connect ChatGPT** copy your link and open the page where you paste it (Claude's Connectors
  settings, ChatGPT's Apps & Connectors), with "Link copied. Paste it in the page that opened." and the few clicks
  left there (3 for Claude, 4 for ChatGPT). *Copy link* stays, for other AI apps.
- **Connect Claude Desktop: no sync needed.** One click adds Saqme to Claude Desktop's settings; quit Claude Desktop,
  open it again, and ask "What's due this week?" in any chat. Nothing to paste and nothing to install (no Node.js): on
  Windows it runs on Windows PowerShell, on macOS and Linux on the Node.js Saqme already uses. Claude gets the same
  tools and instructions as through the link. Without Claude Desktop the row says **Install Claude Desktop**.
  **Disconnect Claude Desktop** takes Saqme out again (so does uninstalling Saqme on Windows).
- **Safe with your files and Claude's settings:** only Saqme's own entry in Claude Desktop's settings is added or
  removed, after a backup (`claude_desktop_config.json.saqme-backup`); a settings file that is not plain JSON is left
  alone. On the lists: ids kept, no list file ever deleted, deletes into *Recently deleted* (25 an hour), view-only
  shared lists left alone, and a list changed in the app at the same moment is never overwritten. With the Microsoft
  Store version of Claude Desktop, Saqme does its work outside that app's private copy of AppData (the cause of the
  2026-10-22 incident), or not at all.
- For developers: `saqme mcp` (Linux/macOS, stdio, relays to the app's new `POST /api/local/mcp`), and
  `desktop/mcp-server.ps1` + `mcp-core.ps1` (Windows); `desktop/mcp-tools.json` is made from `worker/src/mcp.js`
  (`LOCAL_TOOLS`) by `scripts/build-mcp-tools.mjs`. Tests: `desktop/tests/mcp-local.tests.ps1` (new),
  `worker/test/node/claude-desktop.test.js` (new), `shared/fixtures/claude-config.json` (both sides), the widget's
  self-check, `container-check.ps1` (step 3: from inside Claude Desktop's container), uia-check and the browser checks
  (the buttons open the right pages; plain words; 5 steps at most).

**Connect your AI** ([docs/ai.md](docs/ai.md)). With sync on, Claude, ChatGPT and other AI apps can see and change
your lists: in Saqme, **Settings › Use with AI › Copy link**, then paste the link into the AI app (Claude: Settings ›
Connectors › Add custom connector, and it is then in the Claude apps on your phone and computer too; ChatGPT:
Developer mode, then Create). No sign-in, nothing to type. This is now the recommended way; letting an AI app on
your computer edit the list files stays, under *Other ways*.

- **What it can do:** see your lists and today's date in your time zone, find tasks by list, status, date or text, add
  tasks (with steps under them), change, move and delete them (into *Recently deleted*, restorable), and make lists.
  It cannot delete a list. What it changes reaches every device with the next sync.
- **A link of its own:** it is not your sync key (and does not give it away). **Make a new link** replaces it,
  **Disconnect** turns it off; either stops the old link at once. Everyone with sync has one, nothing to set up: a sync
  service set up before gets it with its next update.
- **Careful with deletes:** at most 25 deleted tasks an hour through the link, as the apps hold back mass deletes;
  more is left to you, in the app. At most 120 requests a minute.
- **Settings › Use with AI** is a page of its own on Windows, Linux/macOS and the phone, in plain words: *Connect your
  AI* first (Copy link, step-by-step for Claude and ChatGPT), then (on computers) *Other ways*: the instructions for
  an AI app that edits the list files, which moved there from *Your lists*. docs/ai.md is now a short, plain guide
  first, with the technical part under *Advanced*.
- Lists others share with you live on their owners' sync, so the link cannot reach them; lists you share work as usual.
- For developers: the sync service is an MCP server at `/api/mcp/<key>` (Streamable HTTP, stateless), API 5. Tests:
  `connector.test.js` (the key, each tool, ids, deletes into Recently deleted, no list delete, sync round trip, shared
  lists), `connector-engine.test.js` (the AI's edits in a lists folder's files).

## 1.2.5

- **The lists menu stays open (Windows).** Clicking the list's name at the top opened the lists menu and closed it
  again on the same click, so you could not switch lists with the mouse. It now opens when the click is let go.

## 1.2.4

- **Menu button instead of the gear:** the Settings button at the top left is now ☰ (three lines) on Windows, the phone
  and Linux/macOS. Ctrl+, and everything else about the button are unchanged.

**Settings feel like an app** (Windows, the phone and Linux/macOS alike; docs/design.md, "Motion").

- **No focus ring after a tap or a click.** A violet outline could show around Settings' Back button (and other
  controls) after a tap, mostly on an iPhone, where Safari rings focus the app moves itself. The ring is now for the
  keyboard only, everywhere: Tab brings it, a tap or a click never leaves one (also in a text box, and on Windows
  with *Underline access keys* on).
- **Settings take the header.** While any Settings view is open, the header is only ☰, pressed (the selected tint,
  like a selected tab), and ☰ again closes Settings. The list's name, conflicts and sync (on Windows also Options)
  fade out and keep their room; Windows keeps its window buttons and drag area. Screen readers hear a toggle button.
- **Pages slide.** A Settings page slides in from the right over the one it came from, which moves a little left and
  dims; Back slides it off again (280 ms). Opening Settings from the list and closing them is a quick fade through.
  Nothing waits for a move: taps, clicks, keys and keyboard focus go to the new page at once, quick taps never leave
  a page half moved, and a double click that opened a page counts once.
- **Press feedback.** Rows tint when pressed and fade back; buttons, chips and pills also shrink a little (80 ms in,
  120 ms out). A task's line tints while its text is pressed.
- **Reduce motion** (or Windows' *Animation effects* off): nothing slides or shrinks; views change at once and a
  press only tints.
- Tests: the phone checks test no ring after a click or a tapped text box, the ring after Tab, the header in
  Settings, and quick clicks and keys ending as one view (also with reduce motion); the widget's self-check (MOTION
  OK) and `uia-check.ps1` the same on Windows. `render-widget.ps1 -From` and `scripts/dev/motion-shots.mjs` render
  frames of the moves.
- Windows: the ☰ icon follows a theme change at once (it kept the old theme's colour until a restart).

## 1.2.3

**Sharper on Windows, and a gear for Settings.**

- **Crisp text on Windows:** the window's drop shadow sat on the card that holds everything, so Windows drew the
  whole card, text included, as one bitmap; it now sits on a separate element behind the card (main window, menus,
  popups). Small text uses Display formatting with layout rounding, and the app is per-monitor DPI aware (v2, falling
  back to 8.1 or system), so it stays sharp at 125%/150% and when moved to a monitor with another scale. The window
  and tray icons are decoded at the size they are shown.
- **Gear instead of the logo:** the Settings button at the top left is a gear on Windows, the phone and Linux/macOS.
  Ctrl+, and everything else about the button are unchanged.

**A list file that vanishes can never cost tasks again.** On 2026-10-22 two lists vanished from the real lists
folder on Windows (24 tasks; the delete guard held them, nothing reached other devices). The cause: AI sessions in
Claude Desktop ran Saqme's updater from their shell, and Windows gives programs started there Claude's private copy of
`AppData` even though they have no package identity of their own. The widget restarted inside that copy; saving a list
there (temp file + replace) put the new file in Claude's copy and deleted the real one. Reproduced in a scratch folder
(`scripts\dev\container-check.ps1`).

- **Windows: never inside another app's private copy of `AppData`.** The app, its updater and setup notice it (a probe
  folder made in `AppData` that lands in an app's `LocalCache`), start again outside it through WMI, or refuse to run
  and say why. Every writer of lists and sync state refuses `AppData` there too.
- **A vanished list is written again, never deleted.** A list file gone without going through `lists/.trash` (how the
  apps delete a list) used to be deleted on every device after 10 seconds when it had fewer than 5 tasks (also a list
  shared with others). Now it is always held back, then written again from the last sync, in its old place in the list
  order; the app says so (*Lists written again*). Both engines.
- **An emptied list waits for you.** Every task of a list gone at once (the file emptied or written over by another
  program) is held under *Deletions paused*, however few. Deletes made in the Windows app are never held; on Linux and
  macOS, what one of the app's two engines takes out of a file is a delete for the other, not a pause.
- **Restore them** puts a vanished list back in its old place in the list order, not at the end.
- **Backups.** Both apps keep copies of the lists in the data folder's `backups` (at start, once a day, before an update,
  before confirmed deletions; the 10 newest and one a day for 30 days). **Settings > Your lists > Backups** brings back
  what is missing now, whole lists or tasks, and changes nothing else.
- **Windows: another app's copy.** When another app's private copy of the data folder has lists or tasks the real one
  lacks, the app says so once and **Settings > Your lists** offers to bring them back (that copy is only read).
- **Linux and macOS:** `saqme serve` / `open` refuse to start inside a Flatpak, a strictly confined Snap or a macOS App
  Sandbox (another, empty data folder) unless the folder is named.
- *Use with AI*: the instructions now tell an assistant to edit list files in place and never to start Saqme, its
  updater or setup itself.
- Tests: shared fixtures for both engines (held lists, emptied lists, restore order, backups) and a replay of the
  incident; at the previous release a small or shared list vanishing sent a project delete. `container-check.ps1` and
  the PowerShell unit tests cover the container checks; the widget's self-check makes and restores a backup.

**Saqme without any account, on more systems.** Every app already worked with no Cloudflare account; setup on
Linux and macOS now gets the app running on older systems too, and nothing points a new user at Cloudflare
before they ask for sync.

- **Older Linux (x64, glibc 2.17 to 2.27):** Ubuntu 18.04, Debian 9, RHEL / CentOS 7, Amazon Linux 2 and SLES 12
  used to stop with "glibc is older than Node.js needs". Setup now downloads Node.js 24 (or 22) built for glibc
  2.17 by the Node.js project's unofficial-builds, checked against its checksums. Saqme has no compiled code of its
  own, so Node.js is the only part that has to match the system.
- **macOS 11 to 13.4:** setup downloads Node.js 22 there instead of stopping (Node.js 24 needs macOS 13.5).
- **WSL:** the Linux one-liner without options no longer starts a Cloudflare sign-in. It prints the Windows
  command (the Windows app is the one to use there); `--cloud` / `--cloud-only` still set up sync for the Windows
  app, and `--app` installs the Linux app inside WSL.
- **Phone app without sync:** the welcome screen says that no account is needed. **Settings > Notifications** no
  longer offers a daily summary that never came. It says *Need sync* and why (on a phone, reminders are push
  notifications from your sync service), links to Sync & sharing, and says the summary time applies once the phone
  is paired.
- `pwa-static-check.mjs` (the GitHub Pages copy) also checks that Chrome finds the app installable from its
  sub-folder, and checks the Notifications page without sync, axe included.
- **docs/local-only.md:** what each platform does without an account, how to start, what only works with sync,
  and how that is checked. The README's setup section now opens with *No account needed* and the phone address.
- Tests: `setup-node.test.js` runs the real `setup.sh` against stand-in Node.js downloads for each case; the
  container tests now install on CentOS 7 (glibc 2.17) instead of expecting it to stop.

## 1.2.2

**Use Saqme with your AI.** Your lists are markdown files, so an AI assistant with file access (Claude Desktop or
Claude Code, the ChatGPT desktop app, Cursor, Codex, an MCP filesystem server) can read and manage them. Until now
you had to explain the folder and the format to it every time.

- **Settings > Your lists > Use with AI** (Windows, Linux, macOS): **Copy instructions for your AI** puts a
  ready-made block on the clipboard: this computer's real lists folder, the format (the seven status marks,
  two-space subtasks, `due:` with an optional time, notes as `> ` lines, the `^ids`, one file per list, `.order`),
  how the app picks changes up, and the rules for the AI (never delete a list file, never rewrite a whole file from
  memory, keep the ids). **Save them as a file...** writes the same text as `SAQME.md`, for a Claude Project, a
  skill or `AGENTS.md`; on Windows it refuses the lists folder, where the file would show up as a list.
- **`saqme ai-prompt`** (Linux, macOS) prints the same text.
- The README starts with what this gets you, and **docs/ai.md** has the setup for Claude Desktop and Projects,
  Claude Code, ChatGPT, Cursor and Codex and MCP filesystem servers, and what an AI can't or shouldn't do.
- The text exists once per engine (`rules.ps1`, `local/ai-prompt.mjs`); shared fixtures hold the exact output for
  paths with spaces and Georgian folder names.

## 1.2.1

**Deletions paused: Restore them.** When many tasks vanish from the lists folder at once, deleting them
everywhere is paused, but until now the only way out was *Delete them* or putting the file back by hand.

- **Restore them**, next to *Delete them* (Windows, Linux, macOS; `saqme restore-deletes`): the held-back tasks go
  back into their lists as they were when they last synced: text, status, deadline and its time, notes, subtasks
  under their parents, in their order. Tasks added to the list since stay; a list whose file is gone comes back.
  Then sync carries on, and nothing is deleted anywhere. A list that is being edited is never overwritten: the
  restore waits for it.
- The message under *Deletions paused* says what each choice does.
- **Windows: the self-check no longer touches your lists.** `widget.ps1 -SmokeTest` without `-DataDir` used the real
  data folder (it added test tasks to General and synced them); it now runs in a new temp folder, and refuses a
  `-DataDir` that is the app's own data folder (`%APPDATA%\SaqmeToDo`, `SAQME_DATA_DIR`, a portable copy's). The
  installer and the tests always gave it a folder of its own.

## 1.2.0

**Your sync service can update itself.** Until now your Worker, and the phone app it serves, got a new version
only when the app on a computer updated it: with that computer off or away, phones stayed behind. Now you can give
it a Cloudflare API token once, and it updates itself (opt-in).

- **Settings > Updates** on a paired phone, and under *Your sync service* on Windows, Linux and macOS: its version,
  and *Let it update itself…*: Cloudflare's token page opens filled in (*Workers Scripts: Edit*, on your account
  only), you create the token and paste it, and the sync service checks it with Cloudflare and keeps it as its own
  secret. Setup offers the same in a terminal (or takes `SAQME_UPDATE_TOKEN`).
- Then it looks for a new release every 6 hours, and **Update now** looks at once (at most every 10 minutes).
  **Update by itself** switches the automatic part off; **Remove the token** ends it. The page says how the last
  update went in plain words, and what it did.
- Same rules as the apps' updaters: only this repository's releases, SHA-256 checked, never an older version (and
  never one with a lower API). Each release now carries `saqme-worker-X.Y.Z.bundle`, the Worker as it deploys
  itself.
- Never half updated: the code and the phone app go up as a new version that only one switch makes live, with
  the bindings and secrets kept; the version before stays, and a new version whose database update fails goes back
  to it by itself.
- The apps' updaters, and setup run again from an older copy, leave a sync service that already runs that version
  or a newer one alone. API 4.

## 1.1.3

**Windows: the list's name instead of tabs.** The widget now has the same list switcher as the phone, Linux and
macOS apps: its tab strip is gone, and the title at the top is the current list's name.

- **The title** is the list's name, a shared list's badge, a small ⌄ (it turns while the menu is open) and a
  violet dot when another list has something due (a deadline today or earlier; its tooltip says which), in the
  phone's order. A long name ends in "…".
- **Click it for the lists menu**, under the title: every list in its order, a violet check on the current one,
  its open tasks on the right, or "2 due" (red when one is overdue, amber when they are due today), and **New
  list** below them. Choose a list to switch to it; a click outside or Esc closes the menu.
- **Each list's own menu** (Share, Rename, Move up / Move down, Delete; Leave for a list shared with you) is the
  right-click menu of a list in the menu or of the title, and Shift+F10. A move reopens the lists menu in the new
  order and rewrites `lists\.order`, as dragging a tab did; it is the way to reorder lists, as on the phone. The share icon that appeared on the current tab is gone;
  Share is in that menu.
- **Keyboard:** Left / Right on the title switch lists and Down opens the menu; in it Up / Down, Home / End,
  Enter, Esc. Ctrl+Tab, Ctrl+Shift+Tab, Ctrl+PageUp and Ctrl+PageDown still switch lists. Settings > General >
  Keyboard shortcuts says so.
- The task menu's **Move to list...** (a menu of the other lists, instead of one item per list), and the list
  menus and the delete and new list boxes say "list" instead of "project".
- Accessibility: the title is a menu button that says whether the menu is open, the menu's rows are radio buttons;
  `scripts/dev/uia-check.ps1` checks both. `scripts/dev/render-widget.ps1 -Menu` renders the open menu. Shift+F10 on the title
  now opens the list's own menu (it used to open the selected task's).
- The README images show the new look.
- A selected closed task (done, failed, abandoned) is drawn in smoke grey instead of closed grey, which was under
  4.5 : 1 on the selection tint (3.9 dark, 4.3 light); the strike-through still says closed. The phone app did
  this already.
- `playwright` and `axe-core` are devDependencies of `worker/`, so `npm install` is all the browser checks need
  (plus `npx playwright install chromium`).

## 1.1.2

**Phone, Linux and macOS: the list's name instead of tabs.** The phone app (also the window of the Linux/macOS
app) has no tab strip any more: the title at the top is the current list's name, and it switches lists. The
Windows widget keeps its tabs.

- **The title** is the list's name in large type with a small ⌄. A violet dot after it says another list has
  something due (a deadline today or earlier). A long name, Georgian too, ends in "…" (the menu shows it
  whole); Settings and sync keep their places.
- **Tap it for the lists menu**, under the title over a dimmed list: every list in its order, a violet check on
  the current one, its open tasks on the right, or "2 due" when tasks are due (red when one is overdue, amber
  when they are due today), and **New list** below them. Choose a list to switch to it; a tap outside or Esc
  closes the menu.
- **Each list's own menu** (Share, Rename, Move up / down, Delete; Leave and Move to my Saqme app for a list
  shared with you) opens with a long press or a right-click on the list in that menu, or on the title for the
  current list: everything the tabs offered is still there. After a move the lists menu opens again, in the new
  order.
- **Swipe** the list to the left or right for the next or previous list. Scrolling, dragging a task by its
  handle and long presses work as before; with *reduce motion* the list just changes, without sliding.
- **Keyboard:** Left / Right on the title switch lists, Enter or Down opens the menu; in it Up / Down, Home /
  End and a typed letter move, Enter switches, Esc closes, Ctrl+M (or Shift+F10) opens the list's own menu.
  Settings > General > Keyboard shortcuts lists them.
- The task menu's **Move to list…** and the new list, rename and delete sheets say "list" instead of "project".
- Lifting the finger after a long press (on a task or a list) can no longer land on the menu it just opened and
  close it again.
- Accessibility: the title is a menu button that says the list's name, and with the dot which list has
  something due; the menu is a real menu (the lists as radio items). The browser checks (`worker/test/ui`) cover
  it: axe on the menu and a list's own menu in both themes, the keys, focus, *reduce motion*, 200 % zoom, and in
  the touch walkthrough swipes, long presses, "1 due" and a long Georgian name.

## 1.1.1

**Phone, Linux and macOS: the same grouped look and Settings pages as on Windows.** The phone app is also the
window of the Linux/macOS app, so this one change covers all three.

- **The list:** each list's tasks are a rounded card a shade lighter than the window, one line per task with
  hairlines that start where the text starts; subtasks are indented inside the card, their hairlines too. Open
  notes are quiet text under the task instead of a box. The deadline, subtask count and notes mark are on the
  right of the task's line when the window is wide enough (from 440 px: the phone turned sideways, a tablet, the
  Linux/macOS window) and under the text on a phone held upright, where the text would otherwise get too narrow.
  *Postponed* and *Completed* are cards under their headings, *Completed* opens and closes from its heading, and
  the add line is a card of its own at the bottom, above the iPhone's home indicator. Editing, statuses,
  deadlines, notes, drag and drop, the task menu, long-press and the keyboard work as before.
- **Settings is a short list of pages** in two cards: *General* (theme; *Keyboard shortcuts* where there is a
  keyboard), *Notifications* (daily summary; on the phone the notifications switch and *Send a test
  notification*), *Sync & sharing* (pairing or how sync stands, *Sync now*, *Pair a phone*, conflicts, joining
  and leaving shared lists; in the Linux/macOS window *Set up sync* or *Connect*), *Your lists* (export, import,
  *Recently deleted*; the lists folder in the Linux/macOS window); then *App*: *Updates* (Linux/macOS window)
  and *About*. Each row shows how it stands, with a violet dot when something needs a look (a conflict, paused
  deletions, an update). Back and Esc go one level up.
- **Rare and risky actions moved down:** *Unpair this device* (phone) and *Turn off sync* (Linux, macOS) are
  under **Advanced** at the bottom of Sync & sharing. *Deletions paused* shows below the everyday rows when it
  happens.
- **The version** is on a quiet line at the bottom of every Settings page and in *About*; in the Linux/macOS
  window the line says when an update is available or waits for the Cloudflare sign-in, and opens Updates.
- **Share, Conflicts and Recently deleted** look the same way: in *Share* each person is one row that opens
  their access (*Can edit*, *Can view*) and *Revoke* or *Cancel invite*; *Conflicts* shows both versions in full
  under the task's text; *Recently deleted* is grouped by list.
- Settings say the same as before, shorter, and nothing was removed; the *Conflicts* row shows when there is
  something to pick (as the badge in the tab strip does). The phone app has no Updates page (it updates with
  your sync service; About says so) and nothing Windows-only (start with Windows, the tray).
- Accessibility: every row is one control with a name and a description; *Notifications* and *Install updates
  automatically* are switches, *Advanced* and the people in *Share* are disclosures. Opening a page puts focus
  on its Back button, going back returns it to the row you came from. A selected completed task is drawn in a
  colour that keeps 4.5 : 1 on the selection tint. The browser checks (`worker/test/ui`) cover the new pages:
  axe on every page in both themes, focus and Esc, the switch, Advanced, and 200 % zoom on Sync & sharing.
- The Linux/macOS app's messages and `setup.sh` name the pages the new way (*Settings > Sync & sharing*).

**Windows: a calmer, grouped look for the list and Settings.**

- **Grouped cards, one line per row**, like the iPhone's Settings: related rows sit together in a rounded card,
  a shade lighter than the window in both themes, with hairlines between them that start where the text starts.
  A row is one line: an optional icon, its name, and on the right a short value ("Off", "10:00", "Synced 2 min
  ago", "1.1.0"), a chevron, a switch or a small button. The explanations that sat under each setting are now a
  short note under the card, the value on the right, or the tooltip (and what a screen reader reads).
- **The list:** each list's tasks are a card; subtasks are indented inside it with their hairlines indented too.
  The deadline, the subtask count and the notes mark are on the right of the task's line (under it in a window
  narrower than 380 px, so the text keeps its line); open notes are quiet text under the task. *Postponed* and
  *Completed* are cards under their headings, and *Completed* opens and closes from its heading. The add line is
  a card of its own at the bottom. Statuses, drag and drop, Alt+Up / Down, editing, Ctrl+Z and the notices work
  as before; selecting with the arrow keys is quicker in long lists.
- **Settings** is two cards of pages (*General*, *Notifications*, *Sync & sharing*, *Your lists*; then *App*:
  *Updates*, *About*), each with an icon and how it stands. On every page actions are rows (*Sync now*, *Set up
  sync*, *Open the lists folder*; *Turn off sync* in red), the link boxes are rows with their button, and
  *Advanced* is a row that opens the rest of its card. *Share*, *Conflicts*, *Recently deleted* (now grouped by
  list), *Pair phone* and *Keyboard shortcuts* look the same way; in *Share*, each person is one row whose menu
  changes their access or revokes it.
- The design tokens have the card colours and sizes (`design/tokens.json`; docs/design.md, "Grouped lists"), and
  the tests check their contrast in both themes. The self-check now also checks the cards (corners, hairlines,
  one line per row), and `scripts/dev/uia-check.ps1` what a screen reader meets in them;
  `scripts/dev/render-widget.ps1 -Open` renders the list as it looks in use (notes open, Completed shown).

**Windows: Settings is easier to read, and the version is easy to find.**

- **Settings is a short list of pages** instead of one long page: *General* (theme, start with Windows,
  keyboard shortcuts), *Notifications* (daily summary, test notification), *Sync & sharing* (set up sync or how
  it stands, pair phone, conflicts, join and leave shared lists), *Your lists* (lists folder, recently deleted),
  *Updates* and *About*. Each row shows how it stands, with a violet dot when something needs a look (an update,
  a conflict, paused deletions). Esc goes back one level; the cloud icon opens Sync & sharing directly.
- **Rare and risky actions moved down:** *Turn off sync* is under **Advanced** at the bottom of Sync & sharing,
  next to how to get a new sync key and (new) a button that opens the sync log. *Deletions paused* shows below
  the everyday rows when it happens.
- **The version** is on a quiet line at the bottom of every Settings page, in *About* (with where the app is
  installed and an *Open folder* for your data), and in the tray icon's tooltip. When an update is available or
  waits for the Cloudflare sign-in, the line gets a dot and says so; click it for Updates.
- Keyboard and screen readers: opening a page puts focus on its title (its Back button), going back returns to
  the row you came from, and a page that refreshes (sync status) keeps focus where it was. *Advanced* reports
  expanded or collapsed to Narrator.
- Nothing was removed and settings are kept as they were (same file, same values). The self-check covers every
  page, every setting on it and the version line; `scripts/dev/uia-check.ps1` walks all pages through UI
  Automation, and `scripts/dev/render-widget.ps1` can render any page, full length (`-Full`) and at its most
  crowded (`-Busy`).

## 1.1.0

**Updates without commands.** From this version on the app updates itself, your Worker and the phone app with
it; you never need to run a command after an update. **Installs from before 1.1.0 need setup run once more**
(the one-liner, `setup.cmd` or `scripts/setup.sh`, as when you installed it) to get the updater; it keeps your
lists, settings and sync.

- The app checks this repository's GitHub Releases when it starts and about once a day. **Settings > Updates**
  shows *Update available* with **Update now**, and **Install updates automatically** (on by default) installs
  it while the app is idle. Linux and macOS: `saqme update` too.
- The download is checked against the release's manifest (size and SHA-256) before anything is installed.
  Each version gets a folder of its own next to the one that runs, has to pass its self-check, and only then
  becomes the current one (one atomic switch). The version before stays: if the new one does not start, the app
  goes back to it by itself and says so. Lists and data are never touched.
- **Your Worker is updated first**, code and phone app only: its keys, database and pairings stay. It uses the
  Cloudflare sign-in setup made and the Node.js and wrangler setup installed (missing ones come back quietly).
  If the sign-in expired, Settings > Updates shows **Sign in to Cloudflare to finish the update**, and the
  update finishes after one click in the browser. If the Worker cannot be updated, the apps update only when
  they work with the Worker that runs; otherwise the whole update waits and says why, so sync never breaks
  halfway.
- **The Worker updates its own database** on the first request after a deploy (no more `wrangler d1
  migrations apply`), also on databases wrangler migrated before; two first requests at once apply a
  migration once.
- **Versions talk.** `/api/config`, `/api/health` and every sync answer say the Worker's version and API
  level, so the apps tell "your sync service is not updated yet" from an error; old and new apps and Workers
  keep syncing with each other. The phone app picks up a new version when it is opened or comes back to the
  foreground, and says *Saqme was updated to …*.
- **Releases:** a `vX.Y.Z` tag builds and publishes them (`.github/workflows/release.yml`); the version is
  written in one place, `worker/package.json`. See CONTRIBUTING.md, "How to ship an update".
- Setup: from a WSL folder on Windows (`\\wsl.localhost\...`) it works now (it used PowerShell's own form of
  the path, which Node.js and cmd.exe cannot open). Run from the web, it installs the newest release, checked
  against its checksum. On Windows the cloud part downloads Node.js just for Saqme when there is none (no
  winget, no administrator prompt).
- Setup's cloud part on an account that already has Saqme's database but no saved state (a new computer, a
  reinstall) reuses the access key of the desktop app instead of stopping with "already set up in this
  Cloudflare account", and leaves the Worker's keys as they are unless it is a first setup or a new key
  (`-RotateToken`). An update never touches them.
- A setup or an update that stops halfway always starts the app again if it was running.

**Shared lists.** Share a list with someone: right-click its tab (long-press on the phone) and choose
**Share…**, give the person a name only you see, pick *Can edit* or *Can view*, and send them the invite
link. It works once, for 24 hours. The list stays on your own sync service; they sync that one list from
there with a key of their own (no Cloudflare account needed on their side, and not even Saqme), next to
their own sync or without one. The Share view lists everyone who has the list, with their access, when they
joined, and **Revoke** (their key stops working at once) or **Cancel invite**. Shared tabs show a small badge.

- **The invite page** offers three ways in: use the list right now in the browser (nothing to install, no
  account, no sync), open it in Saqme To Do (setup now registers `saqme://` links on Windows, Linux and
  macOS; the app always asks first), or install Saqme (the one-line installers are on the page). Anywhere,
  pasting the link into **Settings > Sync > Join a shared list** works too (`saqme join LINK` on Linux and
  macOS). The phone app also offers to join when the link is on the clipboard, where the browser lets it look
  (on iPhone use Paste in that setting).
- **Started in the browser?** The list's menu there has **Move to my Saqme app**: a one-time link (and QR
  code) that your app opens to take the list over, with no new invite; the browser copy then stops.
- **Phones talk to their own sync service only.** A phone app paired with your sync reaches the lists
  shared with you through it: your Worker joins, syncs and leaves them for the phone, server to server
  (only those three steps, only with an https address, never as an open proxy), and keeps their keys, so
  every phone of yours gets the list from one invite. Leaving on one phone leaves on all of them. The phone
  app's security policy is back to its own address only.
- **Reminders for shared lists on phones:** your own Worker reads the deadlines of the lists shared with you
  and reminds you of them like of your own, at your summary time and in your time zone. In the browser
  (no sync of your own), **Settings > Notifications** asks the list's owner's service to remind you, of that
  list only, at your time. Never both at once.
- On a computer the shared list is a markdown file like the others, so editors and AI assistants keep
  working on it; its changes go to its owner's service only (`lists/.remotes.json` says which file is
  whose; the keys are in `sync/remotes.json`). A name you already have becomes "Groceries (from nuca)"; the
  phone app shows its tab that way too.
- Your own sync, several lists from different people, and your own lists shared out all work side by side.
  Turning your own sync off keeps the shared lists (on a phone they wait until it is paired again).
- A view-only list cannot be changed in the apps. Edited in its file anyway, it goes back to the owner's
  version, and what was typed is kept under **Conflicts** as *Not saved*, to copy.
- **Leave** replaces Delete on a shared tab: the list goes from your device, nothing changes on the owner's.
  If the owner stops sharing it, it stays with you as your own list, and the app says so.
- Moving a task between your own list and a shared one copies it there and deletes it here (restorable).
- The Worker's new database tables come with the update by themselves (see above), on both sides if both
  have sync. A manual test plan: `docs/testing-shared-lists.md`.

Fixes from testing on a real iPhone, a real Windows install and a real Cloudflare deploy.

- **Windows: dragging a task (or Alt+Up / Alt+Down) deleted it.** Every drag removed the dragged task and its
  subtasks from the list, and sync then deleted them on every device. Moves now never drop a task (a drop
  that cannot be done changes nothing), and every save is checked: a change that would remove tasks nobody
  deleted is not saved. New on Windows: Ctrl+Z undoes the last change, and *Settings > Data > Recently
  deleted* restores deleted tasks for 30 days (with sync, also those deleted on other devices).

- iPhone: the app on the Home Screen pairs with a short one-time code (shown under every QR code, and in
  Safari right after the link pairs it). iOS starts Home Screen apps unpaired, so the link alone never
  reached them. Pasting the link still works; the key now leaves the address bar at once.
- Windows: the tab strip ends before the buttons on its right; projects that don't fit fade out and are
  listed under a "more" button, the current one is always scrolled into view, "+" stays visible, and long
  names end in "…". Rows waste less space on the left (phone rows a little too).
- Windows: the switch knob, the QR code's white frame and the close button's hover glyph are drawn again.
- Phone: before you start, the header is just the logo, and it opens Settings.
- Setup: with `-DeviceLogin` it says to open the address and enter the code (shown where they stand out);
  it stops with an explanation when run from inside another app's package (a Store app's or an AI
  assistant's shell), where Windows would keep what it installs out of the app's sight. The installer test
  no longer leaves a copy of the app running under the real app's name.

## 1.0.0

The first public version.

- Markdown to-do lists as files, edited in the apps, in any editor or by an AI assistant: a desktop widget on
  Windows, an app window on Linux and macOS, and the phone app (iPhone, Android, any browser).
- Works on one device without an account. Optional sync through your own free Cloudflare account, set up
  from the app's Settings > Sync, merging per task and per field, with conflicts and deletes kept for review.
- Subtasks, seven statuses, deadlines with times, notes with links, reminders, keyboard use and screen
  reader support throughout.
