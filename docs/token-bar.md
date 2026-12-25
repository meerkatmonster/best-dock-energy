---
summary: "Best Dock Energy: the fork's Dock panels, how to build, test, package and verify them."
read_when:
  - Working on the Dock panels, widgets, capacity advice, or temperature history
  - Packaging or installing Best Dock Energy
  - Merging upstream CodexBar into the fork
---

# Best Dock Energy

The fork was called Token Bar during development; see "The name, and what keeps the old one" below.

Best Dock Energy is a fork of [CodexBar](https://github.com/steipete/CodexBar). It keeps everything CodexBar does and adds
two floating panels beside the macOS Dock:

- **Usage panel** (after the Dock by default): each provider's shorter quota window on the left and its longer
  one on the right, one row per provider. Each half is titled with the window name most rows share (Session
  and Weekly for most), or Short and Long when no name has more than half; the tooltip and VoiceOver then name
  a row's own window ("spend", "balance"). Clicking it opens CodexBar's own usage menu above the panel; with
  separate menu bar icons, a click on a provider's row opens that provider's menu (a click elsewhere, or a
  VoiceOver press, opens the one used last). A row dims when its provider's last refresh failed or its
  figures are more than ten minutes old. With a refresh interval of 15 or 30 minutes that is one and a half
  intervals (22.5 or 45 minutes; longer when Low Power Mode stretches the interval), and with Manual five hours, so
  healthy figures are not called old before their own schedule; a failed refresh dims at once either way. An official
  logo is never dimmed, in the one-icon grid too. The tooltip and the accessibility value say how old they are
  ("Updated 3 min ago", "Out of date: updated 19 min ago", "Couldn't refresh. Showing figures from just now."). A
  reset time that has already passed shows as "reset" rather than a countdown until the next refresh brings new
  figures.
  **What the tooltip says.** One line per provider, also VoiceOver's value, in this order: the limits; a model's
  weekly limit, when it has less left than the week ("weekly (Fable) 12% left"); limits the provider does not
  report; where the present pace leads; today's use; an outage; how old the figures are. For example: "Claude: session 64% left
  (resets in 2 hr), weekly 41% left (resets in 3 days 12 hr). At this pace the weekly limit runs out in 2 days 10 hr,
  1 day 2 hr before it resets. To make it last, use about 11% a day. Today: 84M tokens, about $62.00 at API prices.
  Updated 2 min ago."
  - *Pace* is CodexBar's own forecast (`UsagePace`, with its learned Codex pace and work days), judged when the figures
    were fetched. The limit that runs out first is named, or that the limits last; nothing is said early in a window,
    without a reset time, when the forecast is uncertain, or for figures that are out of date. A model's weekly limit
    named beside the week is judged too (`TokenBarModelWeek`). Nothing is said to last while the week or that model
    limit is used up, or while the model limit has no forecast. The daily share is only given for a 7-day limit that
    runs out early (not for a model's), per work day where work days are set.
  - *Today* needs **Track costs** and uses only what it has already read into memory; it never starts a scan. The cost
    is left out unless every token counted has a known price. A partial scan, or a day that leaves out a Codex
    session forked from one whose log is gone, reads "at least".
  - *An outage* ("Its status page reports a major outage.") is said while **Check provider status** is on and that
    provider's own page, read within the last hour, reports a minor, major or critical one. Planned maintenance and an
    unreadable page are not mentioned.
  - *No figures.* A provider that has never been read says what is in the way ("Install the Codex CLI to see usage",
    "Couldn't get usage. Click for details."). One that answered without any limit says so ("Codex isn't reporting
    session or weekly limits."); if it reported a credit balance and **Show credits & extra usage** is on, the row
    draws the balance, labelled "credits", across both cells, or its usual dashes where that would be too small to
    read.
  - "Click for details, right-click for options" ends the tooltip until a menu has been opened from the panel once
    (`tokenBarDockUsageMenuOpened`).

  **Expected pace** (Settings → Dock → Show expected pace, off by default, `tokenBarDockShowsExpectedPace`) puts a thin
  mark on each bar where even use would be by now.
  **Refreshing.** Adaptive waits up to 30 minutes when CodexBar's menu has not been opened for a while. While the
  usage panel can be seen (shown, not covered by a full-screen app, session unlocked, displays awake) it waits at most
  five, except in Low Power Mode or on a hot Mac. Fixed intervals and Manual are left as chosen.
  **Fitting.** Reset countdowns are decided once for the whole panel: every row with a reset shows one, or none
  does. On a side Dock the rows stop growing at 30 reference points, are centred with their title in each half,
  and use spare height for the countdown on a line under the figure. Providers there is no room for are counted
  as "+2" beside the weekly title (and in the one-icon grid's corner when the agents badge is not in it), and the
  tooltip says they are in the usage menu. Under 34 pt Dock icons there are no titles, so from two icons up only the
  tooltip tells. Titles try a smaller size before they shrink to initials.
  **Durations** are compact on the panel (`2h 14m`, `3d 4h`) and words in tooltips and VoiceOver ("2 hr 14 min").
  **Quota colours.** A figure is drawn in the label colour and its bar in the provider's own tint (Codex teal,
  Claude terracotta), a low window included: 21% left looks like 72% left. Colour is a warning only at the end:

  | Window | Showing left | Showing used | Figure and bar |
  | --- | --- | --- | --- |
  | Normal | 11% or more | 89% or less | Label colour and provider tint |
  | Critical | 1–10% | 90–99% | Amber |
  | Exhausted | 0% | 100% | Red (with nothing left to fill, the empty track is faintly red with a red outline) |

  The state follows the whole percent on screen, so a "10%" is never drawn as normal. Colour is not the only signal:
  the figure says how much is left, wide panels show the time to the reset beside it, and the tooltip and VoiceOver
  give both at every width. The widget strip keeps its own thresholds (`DockUsageLevel`).

  **No limit.** When a fresh reading reports a session or weekly window but not the other, the missing one reads
  **No limit** (**∞** where the words do not fit) with no bar, because an empty bar looks like missing data or a
  used-up quota. The tooltip and VoiceOver name the provider and the window and say the other limit still applies.
  A provider whose windows are not a session and a week ("Balance", "Spend") keeps the dash, because a balance that
  is not reported is not unlimited; its tooltip names the missing one. A failed or out-of-date reading, or one with
  neither window, is not taken to mean there is no limit either: it keeps the dash, the empty bar and the dimming
  above. An omitted session is what Claude reports for
  [verified Ultra accounts](https://support.claude.com/en/articles/17728952-what-is-the-ultra-plan), which have no
  five-hour limit; Claude's sentence says so. The panel's words, drawn and spoken, are in `DockUsageText.catalog`
  and every locale's `dock_usage_*` keys.

  **A week known only per model.** When a provider reports neither of its two windows but does report Claude's
  model-scoped weekly ones, the most constrained of those is drawn as the week, as upstream's menu bar metric
  does, and the tooltip names it ("weekly (Fable) 92% left").
- **Widget strip** (the Dock's other end): CPU, memory, GPU, temperature, network, battery, calendar, clock, disk,
  volume and a world clock (the temperature and the world clock are off by default). Each is optional and ranked in
  **Settings → Dock**; when the Dock grows, the lowest-ranked widgets hide first.
  **Strip layout.** Every ring's figure takes one shared size (the largest at which all fit), and the main values
  (ring figures, battery, the calendar's day and event title, both clocks) sit on one baseline, `midY − 2 × scale`,
  with the text widgets' caption lines on another, `midY − 14 × scale`. Beside the calendar, the clock drops its
  date. A muted volume shows the muted symbol and MUTED; memory reads PRESSURE, in the ring's colour, when memory
  pressure (not the share in use) is what colours it. The network trend is blue down and violet up; orange and red
  mean a reading needs attention. On a side Dock the calendar shows only its date block and, under it, today's next
  start time ("Until 8:00 PM" for an event in progress); the title is in the hover text.
  **Network peaks.** Click the widget strip to see **Peak (last 60 s)** below Network. The down and up arrows
  show the highest sampled rates in each direction, which may have occurred at different times. Keep Network
  visible for continuous sampling. Only existing readings count, so a hidden widget can leave gaps. Peaks stay
  in memory and reset when sampling restarts or the counter baseline is lost.
  **Calendar times.** An event in progress reads "Until 8:00 PM", or "Until Fri 8:00 PM" when it ends on a later
  day. A range that crosses midnight names its end day, and its start day too when that is not today
  ("Wed 11:30 PM – Thu 1:30 AM"). The widget menu uses the same words.
  **Durations** are compact on the strip ("5h 12m left") and in words in menus, hover text and VoiceOver
  ("5 hr 12 min left").

Both panels in the Glass style carry a resting black shade of 0.35 under their readout
(`DockPanelController.glassRestingShade`, drawn by the attention overlay's shade layer), so over a light wallpaper
the glass measures L ≈ 0.11–0.14 and white text keeps 4.5:1, secondary text 3:1. Without it the clear glass came out
mid-grey (L ≈ 0.29) and white text fell to about 2.7:1. Over a dark wallpaper it changes little.

**Right-click menus** hold only what a right-click is for, in the app's language. The usage panel's has Refresh
Now, Width, Side, the Orca agents items, Dock Settings… and Quit Best Dock Energy. The widget strip's has Widgets, Hide
Widgets, Dock Settings… and Quit Best Dock Energy, plus Resume All Agents while a pause may hold agents. Pause All
Agents… is disabled while Orca is not running or cannot be read, as in the Agents menu; Resume All Agents never
is. Size, style,
crowding and full-screen behaviour are in **Settings → Dock** only, which is ordered: usage panel, Orca agents,
widgets, appearance, keyboard shortcut, then the two histories.

**Keyboard shortcuts.** Settings → Dock → Keyboard shortcut records two, both unset until then: one opens the widget
menu, the other the Orca agents menu (offered, and registered, only while Orca agents are shown). They work from any
app. Pressing one again closes its menu; while any other menu or a dialog is open it does nothing. If the panel is
hidden, has no room or is behind a full-screen app, the menu opens where the panel would be, and an invisible window
holds the key focus so the arrow keys and Escape work (`DockPanelController.menuAnchor`, `TokenBarMenuShortcuts`).

**Size** in Settings is Standard (laid out for Dock icons of at least 48 pt), Large (at least 64 pt, so text is a third
bigger) or Match Dock size (no minimum). A Dock with larger icons than the minimum is followed. Large takes more room
beside the Dock, so more widgets wait for room and the usage panel narrows sooner. It is stored in
`tokenBarDockUsesLargeSize`; `tokenBarDockMatchesDockSize` keeps its old meaning and wins, so an older version reads
Standard. `TokenBarDockDemo --large` previews it.

**Side** in Settings names the Dock's end each panel sits at. After a drag it adds and selects "Where you dragged
it"; choosing an end puts the panel back there. Each panel's right-click menu has the same Side, and ticks neither end
meanwhile.

**Dragging.** Either panel stays where it is dropped, through setting changes, a Dock that changes and a relaunch.
Dropped near an end of the Dock it attaches there, and if the other panel is at that end the two swap. Side does the
same. What was done last wins, and the other panel moves only when its place is needed: once swapped, it stays
(`DockPanelPreferences.placeUsage(at:)`, `placeWidgets(at:)`). A panel wider than the room at that end narrows to fit it;
an end without room for one icon, or for the full width when the panels must not narrow, takes none. The widget strip takes the end the usage panel leaves,
and gets a place of its own, stored in `tokenBarDockWidgetsPlacement`, only when it is moved itself or would otherwise
follow the usage panel. The panels never cover each other: one dragged along the edge steps aside for one attached to
the Dock, and of two dragged ones the strip steps aside. Its stored place is kept, so it returns once there is room. A
dragged strip shows the widgets that fit on its side of the Dock, as an attached one does, so it stays on the Dock's
row; only when neither side has room for one widget does it rise above the Dock
(`DockPanelPreferences.systemStatsPlacement`, `DockPanelPlacementResolver.availableWidgetLength`).

It records each day's peak chip temperature while the temperature widget shows (see "Temperature history" below).

By default it gets Claude and Codex usage by running your own `claude` and `codex` commands, not by reading their
saved sign-ins (see "Credential and sensor defaults" below).

It also records memory and disk history and, once it holds at least seven days and 24 hours of readings, says
whether more memory or storage would help ("Is this Mac enough?").

The widget menu also shows:
- **Heat**, only while macOS reports a serious or critical thermal state: "High: macOS may be slowing this Mac" or
  "Critical: macOS is slowing this Mac". It is macOS's own verdict (`ProcessInfo.thermalState`), not a sensor reading,
  so it shows with the temperature switched off too. The strip's hover text and accessibility value then end with the
  same news.
- **Battery health** and **Battery cycles** under More Readings, on Macs with a battery. They come from
  `system_profiler -json SPPowerDataType`, run in the background when the menu opens, stopped after three seconds, at
  most once a day. Only those two figures are decoded; the rest of the report, serial number included, is dropped.
- **Charger** under More Readings: what the connected charger can deliver, in watts, as macOS reports it
  (`IOPSCopyExternalPowerAdapterDetails`), not what it delivers now. The row is there while a Mac with a battery is
  plugged in and the charger says. Read only for the menu.
- **Memory by Program**: processes with the same kernel name added together, with how many there are. It uses the `ps`
  list the menu already reads. Shared memory is counted once per process, so a sum says "about".

These features run only in a bundle `Scripts/package_tokenbar.sh` produced: it marks the bundle with
`TokenBarFeatures` in Info.plist. Any other build of this source, such as upstream's `package_app.sh`,
`compile_and_run.sh` or a bare `swift run CodexBar`, behaves like CodexBar: no panels, no Settings → Dock, no
capacity recording, and no Calendar or Accessibility requests. For one launch of a development build, set
`TOKENBAR_FEATURES=1` in its environment (or `0` to switch them off in a packaged Best Dock Energy).

## Credential and sensor defaults

Best Dock Energy is meant to be safe to give to other people, so out of the box it does not read another app's sign-in or
use an undocumented macOS interface. Everything upstream CodexBar can do is still there as a choice. These rules
apply to Best Dock Energy builds only (`TokenBarCredentialPolicy`, which asks `TokenBarBuild`: the `TokenBarFeatures`
marker or `TOKENBAR_FEATURES`, for the app and for the `CodexBarCLI` helper inside it).

**Why Claude.** Anthropic's [Claude Code legal page](https://code.claude.com/docs/en/legal-and-compliance) says
developers "may not collect, store, or intermediate Claude.ai credentials or session tokens", while a user signing
in to the unmodified Claude Code binary is fine. Running that binary is the route that keeps Best Dock Energy out of the
credential. **Why OpenAI.** OpenAI's terms restrict automated extraction in less specific words, which may cover
reusing Codex's saved sign-in or ChatGPT cookies against its web endpoints, and the local `codex` command does the
job without either.

| | Best Dock Energy's default | Still available |
| --- | --- | --- |
| Claude usage source | **CLI**: runs your `claude` and reads `/usage` | OAuth API, Web API (cookies) and Auto, picked in Settings → Providers → Claude, with a warning; an Admin API key |
| Claude token renewal | Never, with any source | Not available: run `claude` once, which renews its own token |
| Codex quota source | **CLI**: asks your `codex` | OAuth API and Auto, with a warning; PAT |
| OpenAI web extras (ChatGPT cookies) | Off | The switch in Settings → Providers → Codex; its cookie row then carries a warning |

- **Who gets the new source.** Only a provider nobody has configured: `~/.config/codexbar/config.json` has no entry
  for it (a fresh install has no file at all), and no old `claudeUsageDataSource` or `codexUsageDataSource` is saved
  in Best Dock Energy's defaults. Its new entry is written with `"source": "cli"`. An entry that already exists is left as it
  is, with or without a source, so an earlier install keeps Auto. CodexBar reads the same file: if it was run first,
  Best Dock Energy finds its entries and keeps Auto; if it is installed after Best Dock Energy, it starts with CLI too.
- **Cookies.** Upstream turns OpenAI web extras on when it finds an existing config without a choice. Best Dock Energy does
  not take that as consent, and leaves such a config unwritten. A saved preference is kept.
- **Browser cookies come from the browser's normal session only.** Since SweetCookieKit 0.6.1, a sign-in found only
  inside a Firefox container is not used, nor is a Chromium cookie partitioned to an embedding site.
- **The Claude CLI source reads no cookie it imported.** Upstream adds prepaid-balance and web details to CLI results
  from a browser session cached earlier (a cache CodexBar shares). Best Dock Energy does that only with a cookie header you
  pasted yourself.
- **The Codex CLI source reads no token for extras.** Upstream fetches reset credits with Codex's saved token after
  any source; Best Dock Energy skips that with the CLI source, so Limit Reset Credits can be missing until you pick OAuth
  API or Auto. With an added account that spans several workspaces, the CLI shows the workspace its sign-in selected.
- **No token renewal.** With OAuth or Auto, an expired token is neither renewed at Anthropic's token endpoint with
  Claude Code's client ID nor by starting `claude` just to renew it. A manual refresh falls back to `claude`'s own
  `/usage`, Auto moves to its next source, and otherwise Best Dock Energy says "Run claude once to renew it".
- **A missing command is not an error.** With the CLI source and no `claude` (or `codex`) installed, the menu says
  "Install Claude Code to see usage" and Settings says where to get it.

What this does not change: with the CLI source Best Dock Energy still reads local, non-secret facts (the account ID in
Claude's config file, the modification time of its credentials file, Codex's account email and plan from
`~/.codex/auth.json`) and local session logs for cost estimates. Adding a Codex account in Best Dock Energy still asks
ChatGPT for that account's workspaces. Token accounts, claude-swap and other providers behave as upstream; they are
set up by hand. The Codex OAuth source, when chosen, still renews Codex's token at `auth.openai.com`; the public
README and `PRIVACY.md` say so.

**First-launch detection.** Upstream turns on Codex, Claude, Gemini and Antigravity when it finds their tools
(`ProviderDetectionPolicy`). In Best Dock Energy builds `TokenBarCredentialPolicy.enablementAfterDetection` decides what it
writes:

- **Gemini and Antigravity are never turned on by it** (`providersNotEnabledByDetection`): every Gemini source reads
  another app's sign-in (the Gemini CLI's `oauth_creds.json`, renewed with that CLI's client ID, or Google cookies),
  and Antigravity runs `agy`, which uses its own Google sign-in. Their entries are left as they are, so one already enabled
  stays enabled. Their usage source row in Settings → Providers carries a warning (`tokenbar_gemini_sign_in_warning`,
  `tokenbar_antigravity_sign_in_warning`).
- **Claude and Codex are turned on** only when their entry's source is CLI (a fresh install's) or a key you entered;
  with Auto, OAuth or Web they are turned on only if the entry was already enabled. A tool that is not found turns
  its provider off, as upstream.
- **It looks again** at the next launch while neither `codex` nor `claude` was found, so a tool installed later turns
  up by itself (`SettingsStore+TokenBarDetection.swift`). Each unfinished look saves which providers it left on, and
  the Claude and Codex sources, in `tokenBarDetectionLeftProviders`; if they differ at the next launch the user has
  chosen, and detection ends without writing anything. Installs whose detection had already finished are not looked
  at again.
- No other provider is turned on by detection. Alibaba's own auto-enable uses only an API key you entered or set in
  the environment, and the rest are enabled by a user action (a login flow, the Gemini migration button). The hidden Debug pane's Claude probe also behaves as upstream.

**Pace warnings.** Upstream's "running out before reset" notifications are off until chosen. A fresh install of a
Best Dock Energy build has them on (`TokenBarPaceWarnings`, marker `tokenBarPaceWarningsOnByDefault`, written once by
the first launch), and there a warning needs two at-risk readings in a row. An install with any sign of earlier use (a
saved refresh interval, finished detection, an Accessibility request, or a CodexBar config file) keeps upstream's
behaviour in full. A warning that is on only by default makes its sound with its notification, so it is silent where
notifications are not allowed. The switch is Settings → Notifications, and using it counts as a choice.

Under the same switch, every Best Dock Energy install, one that turned the switch on itself included, is also warned
when a model's own weekly limit will run out before it resets ("Claude Fable weekly pace warning"). It is the limit the
usage panel names (`TokenBarModelWeek`). The warning always needs two at-risk readings in a row and comes once in a
quota week. It is left out while the regular week's warning says about the same, that is while the week runs out early
too and lasts less than twice as long as the model: 44 and 40 hours are one warning, 44 and 2 hours are two. Like
upstream's, what was warned of is kept in memory, so a relaunch can warn again.

While Claude's account file cannot be read cleanly, its account goes by another name (unknown, or that of its OAuth
sign-in). A pace warning already given moves with it (`tokenBarCarryPaceWarning`), for the session, the week and a model,
so it does not come twice. The limit must reset at the same time, within a minute, as another account may have signed in.

**Asking to show notifications.** Upstream asks at launch. A Best Dock Energy build asks when the user turns an alert
on (the one for a long Orca wait in Settings → Dock included), or when the first alert is due
(`TokenBarNotificationRequest`; `AppNotifications.post` asks, then shows that alert once allowed). The cost: the first
alert waits for the answer, and is lost if the answer is no. An install that has already answered macOS is not asked
again.

**Saved Antigravity sign-ins are kept.** Upstream 0.87.0 reads Antigravity through `agy usage --json` (v1.5.22 or
later) and retired its own Google sign-in and account switching. It then deletes what it had saved. Best Dock Energy
does not use those accounts either, but deletes none of them
(`TokenBarCredentialPolicy.keepsRetiredAntigravityCredentials`). Upstream has three deletions, and each has a hook:
`AntigravityCredentialRetirement` (`~/.codexbar/antigravity/oauth_creds.json` and the Antigravity entry of
`token-accounts.json`), the Antigravity descriptor's `configNormalizer` (the accounts in `config.json`, on every load
and save), and `CodexBarConfigMigrator` (accounts still in `token-accounts.json`, which it deletes after importing the
rest; ours imports them all, and keeps that file when the config already had other Antigravity accounts). An official
CodexBar 0.87.0 or later on the same Mac shares these files and still deletes them. To delete them yourself, remove the
first file and Antigravity's `tokenAccounts` in the config file.

**CPU temperature.** The reading comes from private IOKit sensor calls (see "Things that will surprise you"). A
fresh install starts with it off; **Settings → Dock → Temperature → Show CPU temperature (uses an undocumented
macOS interface)** turns it on (the temperature widget's checkbox is the same switch). While it is off nothing loads
or calls the sensor interface, the widget menu's full reading included. The same rule as for the sources applies: off
only for an install that never chose, that is, no saved widget lists and no sign of an earlier launch. An install from
before this keeps it on if it had it on. Best Dock Energy writes down the widgets an install starts with at its first launch,
and counts one that has already recorded asking for Accessibility as older.

## The name, and what keeps the old one

The public name is **Best Dock Energy** (file-safe form `BestDockEnergy`, as in `BestDockEnergy-1.0.0.dmg`), bundle
identifier `io.github.meerkatmonster.BestDockEnergy` (pause helper `….pause-helper`), repository
`meerkatmonster/best-dock-energy`, release tags `bde-v<version>`. "BDE" is never the product, bundle or window name.
The name and identifiers are set in two places: `APP_NAME` and the default `BUNDLE_ID` in
`Scripts/package_tokenbar.sh`, and `TokenBarProduct` in `Sources/TokenBarPauseKit/TokenBarProduct.swift` (the
Application Support and Logs folder name, the `Logger` subsystem and queue labels, and the identifiers the rename
migration reads). `.github/scripts/tokenbar-release.py`, `Scripts/tokenbar_verify.swift`, `Scripts/tokenbar_notices.py`
(which reads `APP_NAME`), `ProjectLinks` and the string tables repeat them.

**What keeps the development name, on purpose.** Users never see these, and renaming them would only add churn when
merging upstream: the modules `TokenBarDock`, `TokenBarPauseKit` and `TokenBarPauseHelper` (also the helper binary's
name in `Contents/Helpers`), every `TokenBar*` type and test suite, `Sources/CodexBar/TokenBar` and
`Resources/TokenBar`, the `TokenBarFeatures` Info.plist key, `TOKENBAR_*` environment, packaging and CI variable
and secret names, `--tokenbar-clean-relaunch`, the `tokenBar…` defaults keys, the script and workflow file names
(`package_tokenbar.sh`, `tokenbar-release.yml`, …), the icon file names, this document's file name, the
`tokenbar_*` string-table keys, the local signing identity default `Token Bar Dev`, the teamless app-group prefix
`TOKENBAR01`, and the app group itself. Upstream identifiers (`com.steipete.*`, `CodexBarCLI`, the executable
`CodexBar`, the Keychain service) stay too. The CLI is left as upstream ships it; fork builds do not offer to install it.

**The one-time migration** (`ProductRenameMigration`, run from `main()` before anything reads a setting, only in a
bundle whose identifier is exactly `io.github.meerkatmonster.BestDockEnergy`):

- **Settings.** When the new defaults domain holds none of the app's own keys and `dev.tokenbar.TokenBar` has some,
  the app's own keys are copied (not `NSWindow…`, `NSStatusItem…` or other `NS…`, `Apple…`, `com.apple.…`, Sparkle's
  `SU…` or similar system keys). The old domain is never changed or deleted. The decision is final and recorded in
  `productRenameSettingsMigrated`.
- **Application Support.** `~/Library/Application Support/Token Bar` is renamed (atomically, never over an existing
  folder) to `~/Library/Application Support/Best Dock Energy` only when the new folder does not exist, the old one is a
  real folder owned by you (not a symbolic link), and no `paused.json` journal is in it: agents paused by the old
  build must be resumed by it first. The folder is then narrowed to 0700 and its files to 0600. A refusal because of a
  journal, or a failed rename, is tried again at the next launch; anything else is final and recorded in
  `productRenameSupportFolderMigrated`. If the new app ran once while the old folder was blocked, it has already made
  its own folder and the old one is left alone: quit the app, move the files across yourself, and reopen it.
- Not migrated: privacy permissions (Accessibility, Calendar, Automation, Notifications), launch at login, and
  Keychain items the old app created. macOS treats the new identifier as a new app; see "The switch from Token Bar"
  below. The old click-trace log in `~/Library/Logs/Token Bar` is left behind.

### The switch from Token Bar

On a Mac that ran the development build (`/Applications/Token Bar.app`, `dev.tokenbar.TokenBar`):

1. In Token Bar, resume any paused agents, turn launch at login off, and quit it.
2. Install `Best Dock Energy.app` in `/Applications` and open it (from an agent shell, cleanly: see `AGENTS.md`).
   Settings and history arrive on this first launch; `log show --last 10m --predicate 'subsystem ==
   "io.github.meerkatmonster.BestDockEnergy" AND category == "rename"'` says what the migration did.
3. Grant Accessibility (and Calendar, when the widget asks) again, and turn launch at login back on.
4. Delete `/Applications/Token Bar.app`, then `tccutil reset Accessibility dev.tokenbar.TokenBar` and
   `tccutil reset Calendar dev.tokenbar.TokenBar`. After a week, optionally `defaults delete dev.tokenbar.TokenBar`
   and remove `~/Library/Logs/Token Bar`.

## Where the code lives

The fork is kept additive so `upstream/main` stays mergeable.

| Path | What it is |
| --- | --- |
| `Sources/TokenBarDock` | AppKit-only module with no package dependencies: panels, placement math, widgets, system readers, calendar, capacity advisor. |
| `Sources/TokenBarDock/TemperatureRecorder.swift`, `TemperatureHistory.swift`, `DockTemperatureText.swift` | The temperature history: spike rejection and storage; the per-day records; and its words (with catalog keys), formatting and the gauge's peak marker. |
| `Sources/TokenBarPauseKit`, `Sources/TokenBarPauseHelper` | Pause All Agents: the pause journal, kernel process lookup and resume logic (Foundation and Darwin only), and the crash helper embedded in `Contents/Helpers`. See "Pause All Agents" below. |
| `Sources/TokenBarDockDemo` | Runs the panels with sample usage data, for checking layout without the full app. `ReadmeImage.swift` draws the README's picture, with `Sources/TokenBarDock/DockPanelStillImage.swift`. |
| `Sources/CodexBar/TokenBar` | The app-side glue: coordinator, shared settings object, Settings pane, app name, feature gate, usage-menu lookup, `TokenBarAgentsController` (Orca agents and Pause All Agents), and `TokenBarCleanLaunch` (relaunches a copy an agent started; see "Things that will surprise you"). |
| `Sources/CodexBarCore/TokenBar` | `AgentSessionEnvironment`: which environment variables an Orca or Claude Code agent session sets. `TokenBarBuild` and `TokenBarCredentialPolicy`: whether this is a Best Dock Energy build (the `TokenBarFeatures` gate, including bundled helpers), and its credential defaults. `ProjectLinks.swift`: the web addresses the app shows. |
| `Sources/CodexBarCore/CostUsageRefreshPolicy.swift` | How the app trades a short-lived copy in memory for less work per cost refresh. Off until the app installs it. See "Cost refreshes". |
| `Sources/CodexBar/TokenBar/TokenBarAbout.swift` | Settings → About's links and footer, the notices it lists, and what a Best Dock Energy build does where upstream points at CodexBar. See "About, notices and upstream pointers". |
| `Sources/CodexBar/TokenBar/TokenBarUpdates.swift` | What a build with an update feed of our own does with Sparkle: which feed counts, and that nothing is checked or installed before the user agrees. See "Signed updates". |
| `Sources/CodexBar/TokenBar/TokenBarResponseCache.swift` | Deletes, once, the provider replies earlier versions cached on disk. |
| `Sources/CodexBar/Resources/TokenBar`, `Scripts/tokenbar_notices.py` | CodexBar's licence for Acknowledgements and the plain-text notices, and the script that writes both. |
| `Sources/CodexBar/TokenBar/TokenBarCredentialNotices.swift` | The warnings beside sources that read a sign-in, and the "install Claude Code" notice. |
| `Sources/TokenBarDock/DockGeometry.swift`, `DockGeometryMonitor.swift`, `DockBarReader.swift` | Reading the Dock: Accessibility reads and why they fail, the shared monitor and its triggers, frame plausibility and resting thickness, and the helper process that reads the Dock when the Dock refuses Best Dock Energy (see "Things that will surprise you"). |
| `Sources/CodexBar/TokenBar/TokenBarDockReaderHelper.swift` | Runs this executable as the Dock reader helper when started with `--tokenbar-dock-reader`, and names it as the helper the panels may start. |
| `Sources/TokenBarDock/DockAccessibilityMonitor.swift`, `DockAccessibilitySignature.swift`, `DockAccessibilityNotice.swift`, `DockWelcome.swift` | Whether Best Dock Energy is trusted for Accessibility: when to ask, how a grant is noticed, the app's signature fingerprint, and the words and actions shown while it is missing. See "Accessibility and re-signing" below. |
| `Sources/TokenBarDock/DockAttention.swift` | The attention highlight: which summaries trigger it, what it draws for each display setting, its one fade, and its VoiceOver sentence. |
| `Sources/TokenBarDock/OrcaClearedAgents.swift` | Which failed and stopped agents the user cleared: matching, forgetting and saving them. |
| `Sources/TokenBarDock/DockAgentsClear.swift` | The AGENTS section's Clear control: where it goes, how it is drawn, and its words. |
| `Sources/TokenBarDock/DockWidgetText.swift` | Every word the widget strip draws or speaks and the widget menu shows, the capacity advice included, with its catalog key. |
| `Sources/TokenBarDock/DockUsageText.swift` | The words the usage panel draws and speaks, with their catalog keys. |
| `Sources/CodexBar/TokenBar/TokenBarModelWeek.swift` | Which model's weekly limit is tighter than the week. |
| `Sources/CodexBar/TokenBar/TokenBarUsageDetails.swift` | What a usage row says beyond its figures: credits, notices, pace, the daily share, today's use, and when its figures count as out of date. |
| `Sources/CodexBar/TokenBar/UsageStore+TokenBarAdaptiveRefresh.swift` | Adaptive's five-minute limit while the usage panel is watched. |
| `Sources/CodexBar/TokenBar/SettingsStore+TokenBarDetection.swift` | Looking again for `codex` and `claude` at the next launch. |
| `Sources/CodexBar/TokenBar/TokenBarPaceWarnings.swift` | Pace warnings in a fresh install: the default, the two readings, and when the sound plays. |
| `Sources/CodexBar/TokenBar/TokenBarWelcome.swift`, `TokenBarNotificationRequest.swift` | The first-launch window, and when a fork build asks to show notifications. |
| `Sources/CodexBar/TokenBar/TokenBarMenuShortcuts.swift` | The optional keyboard shortcuts for the widget menu and the agents menu, and their Settings section. |
| `Sources/TokenBarDock/DockUsageClick.swift` | Which provider's row a click on the usage panel hit. It follows the row arrangement `DockUsageContentView` draws. |
| `Sources/TokenBarDock/DockAgentsText.swift` | Every word the Orca agents UI shows or speaks, with its catalog key; the app installs a lookup into its string tables at launch. |
| `Sources/TokenBarDock/OrcaWaitAlerts.swift` | When an agent's wait for you is worth a notification, and its words. |
| `Sources/TokenBarDock/OrcaWaitAlertClick.swift`, `Sources/CodexBar/TokenBar/TokenBarAgentWaitNotification.swift` | What a click on that notification opens, and how the notification is told from others. |
| `Sources/CodexBar/TokenBar/TokenBarAgentsAwake.swift`, `Sources/TokenBarDock/SystemPowerState.swift` | "Stay awake only while agents work": when the Mac is kept awake, and the battery and Low Power Mode it depends on. |
| `Tests/TokenBarDockTests` | Swift Testing suites for the module. |
| `Tests/CodexBarTests/TokenBarAppGlueTests.swift` | The feature gate, the update-feed check, the usage-menu choice and the app name. |
| `Tests/CodexBarTests/TokenBarCostRefreshTests.swift` | Cost refreshes: the device number, half-hourly report saves, one folder walk and one decode, one price catalog. |
| `Tests/CodexBarTests/TokenBarAboutTests.swift` | About's links and strings, the notices, documentation links, and the Homebrew and CLI gates. |
| `Tests/CodexBarTests/TokenBarUpdatesTests.swift` | The feed check, the unanswered question and the hidden beta channel. |
| `Tests/CodexBarTests/TokenBarDockUsageRowTests.swift` | The usage panel's rows, the stand-in week and the halves' titles. |
| `Tests/CodexBarTests/TokenBarUsageDetailsTests.swift` | What a usage row says beyond its figures, from a store filled by hand. |
| `Tests/CodexBarTests/TokenBarAdaptiveRefreshTests.swift`, `TokenBarDetectionRetryTests.swift`, `TokenBarPaceWarningTests.swift` | The refresh limit and out-of-date ages; looking again for tools; pace warnings in fresh and used installs. |
| `Tests/CodexBarTests/TokenBarDockMenuTests.swift` | The right-click menus and the words they share with Settings. |
| `Tests/CodexBarTests/TokenBarCredentialDefaultsTests.swift` | The credential defaults, in Best Dock Energy and upstream builds. |
| `Tests/CodexBarTests/ClaudeOAuthDefaultsDomainResolutionTests.swift` | Which defaults domain each build reads Claude consent from. |
| `Scripts/package_tokenbar.sh`, `Scripts/test_package_tokenbar.sh` | Packaging and signing, and its stubbed test. |
| `.github/scripts/tokenbar-release.py`, `test_tokenbar_release.py` | Checking and publishing a release, and its tests against a fake GitHub. See "GitHub Releases". |
| `.github/workflows/tokenbar-ci.yml`, `tokenbar-release.yml` | The fork's CI, and the manual release workflow. |
| `Resources/TokenBar/AppIcon` | The app icon, "The Regular": `TokenBar.svg` (the source), `BestDockEnergy-1024.png` and `TokenBar.icns`. See "The icon" below. |
| `Scripts/tokenbar_icon.sh`, `Scripts/tokenbar_icon.swift` | Regenerate the icon's PNG and `.icns`, `docs/token-bar-icon.png` and `docs/social-preview.png` from the SVG. |
| `Scripts/tokenbar_dock_test.sh` | Runs the module's tests, with or without Xcode. |
| `Scripts/tokenbar_verify.sh`, `Scripts/tokenbar_verify.swift` | Checks the panels on a running app. |

Hooks in upstream files, to re-check after every upstream merge:

- `Package.swift`: the `TokenBarDock` targets, the `TokenBarPauseKit` and `TokenBarPauseHelper` targets and the
  helper's product, and the app's dependency on the module. With `TOKENBAR_PACKAGE=1`, SwiftPM substitutes
  `Sources/CodexBarCLI/TokenBarProviderIcons.swift` for the generated `CLIServeProviderIcons.swift` table.
  `CLIServeWebUI.swift` uses provider IDs for monograms so products sharing a logo get distinct labels, and fills
  `__PROVIDER_LOGO_URLS__` from `TokenBarWebLogos.swift`; `CLIServeWebUI+HTML.swift` draws those as a plain
  `<picture>` (black file, white file under `prefers-color-scheme: dark`) instead of a tinted mask, with a
  `.provider-logo` style. See "Provider icons" below.
- `ProviderBrandIcon.swift` checks `TokenBarBuild.isCurrentProcess` before reading the upstream cache or loading
  provider or plugin artwork, and its `resourceBundle` is no longer private. `TokenBarProviderIcon.swift` draws the
  official artwork for allowlisted providers and rounded template initials for the rest, in the Dock, menus,
  Settings and Usage & Spend. `ProviderBrandIcon.menuBarImage(for:)` is the monogram in a fork build; the menu bar
  item uses it (`StatusItemController.swift`'s `brandIcon`, `StatusItemController+MenuBarLayout.swift`,
  `PluginMenuBarSummaryRenderer.swift`, and the layout preview in `MenuBarLayoutEditor.swift`).
  `StatusItemController+SwitcherViews.swift` does not force a `TokenBarOfficialLogoImage` into a template.
  `SpendDashboardProviderBreakdown.swift` skips logo-specific zoom for these images.
  The app and CLI share `Sources/CodexBarCore/TokenBar/TokenBarMonogram.swift` and `TokenBarOfficialLogo.swift`.
- Messages that send the user to System Settings → Full Disk Access name the app with `TokenBarBuild.appName`
  (Core; the enclosing app's display name in a fork build, "CodexBar" otherwise) instead of a literal "CodexBar":
  `Plugins/ProviderBrowserProfile.swift` (two), `Plugins/ProviderPluginCookieBroker.swift`,
  `Providers/Alibaba/AlibabaCodingPlanSettingsReader.swift`, `Providers/Cursor/CursorStatusProbe.swift`
  (`safariFullDiskAccessHint`, now computed), `Providers/Ollama/OllamaUsageFetcher.swift`, and
  `OpenAIWeb/OpenAIDashboardBrowserCookieImporter.swift` (`fullDiskAccessTarget` names the real bundle). The menu
  bar visibility alert (`MenuBarVisibilityWatcher.swift`) already goes through `L()`, so the packaging's rename of the
  string tables covers it. Provider subtitles about "the CodexBar config file" stay: that file is CodexBar's.
- `Sources/CodexBar/CodexbarApp.swift`: one line at the top of `CodexBarEntryPoint.main()` that hands a process
  started as the Dock reader helper (`--tokenbar-dock-reader`) to `TokenBarDockReaderHelper` and exits when it is
  done; one line in `CodexBarEntryPoint.main()`, before `CodexBarApp.main()`, that
  exits when `TokenBarCleanLaunch.relaunchIfNeeded()` has started a clean copy (it does nothing unless
  `TokenBarFeatures.isEnabled`), then upstream's `CodexBarSingleInstance` check, then one line,
  `TokenBarRenameLaunch.migrateIfNeeded()`, that runs the one-time rename migration (see "The name, and what keeps the
  old one"). Keep that order: the copy that hands over must not hold the lock the clean copy needs, and a second copy
  must not migrate anything. Next, `TokenBarResponseCache.removeAtLaunch()` (see the next entry). Then `startTokenBarDock`, which runs only when `TokenBarFeatures.isEnabled`;
  in `applicationShouldTerminate`, a call to `tokenBarDockCoordinator?.terminationReply(whenSettled:)` (tests replace
  it through `tokenBarTerminationReply`) before upstream's quit work, now in `finishBeforeTermination`, so a deliberate
  quit while Orca agents are paused can ask to resume them. Nil, the default, runs that work at once; when the quit is
  held open (`.terminateLater`), it runs once the choice has been carried out, and the app replies to AppKit exactly
  once; and `makeUpdaterController`, which starts Sparkle only when `UpdateFeed.isConfigured` finds an `SUFeedURL`, in a fork
  build only one with our own key (packaging removes the feed unless given ours, so even a Developer ID–signed Best Dock
  Energy gets the disabled updater). `SparkleUpdaterController` calls `UpdaterPreferenceSync.applySavedChecks` and
  `TokenBarUpdates.allowedChannels` (see "Signed updates"). `makeUpdaterController` asks
  `TokenBarUpstreamPointers.usesHomebrewUpdater` before choosing the Homebrew updater, and the Help menu's address
  comes from `ProjectLinks`.
- `Sources/CodexBarCore/ProviderHTTPClient.swift`: one line in `defaultConfiguration()` that gives the shared provider
  client a 4 MB memory cache and no disk cache, because replies can hold account details. The files earlier versions
  left in `~/Library/Caches/io.github.meerkatmonster.BestDockEnergy` are deleted once by `TokenBarResponseCache`, which
  touches only `URLCache`'s own files in that one folder. `URLSession.shared` (currency rates and model prices, which
  are public) still uses the system's shared cache and may make a new file there.
- Cost tracking (`Sources/CodexBarCore/Vendored/CostUsage`), explained in "Cost refreshes":
  - `CostUsageClaudeCache.swift`: `CostUsageClaudeFileStamp.sameFile` and `==` ignore the device number; the report memo
    can hold its write (`isWriteHeld`, `writeHeldEntries`) and leaves a `.certificate` file meanwhile.
  - `CostUsageScanner+Claude.swift`: `sameFile` in two comparisons, the shared folder listing in
    `inventoryClaudeRoots`, and `isCertificateOnly` in two conditions.
  - `CostUsageStore+ReadView.swift` and `CostUsageStore.swift`: `sharedCodexReport`, dropped soon after its last use.
  - `CostUsageStore+TestHooks.swift`: `refreshPolicy`, so tests can set a policy without changing the process's.
  - `CostUsagePricing.swift`: GPT-5.6 Sol's price after its promotion, the promotion as a dated period in
    `codexHistoricalPricing` (now a list per model), and GPT-6 Sol's Fast rate. `codexBuiltInPricingFingerprint` still
    lists these two as CodexBar 0.87.0 does, and `CodexParserHash` stays its value too: both apps share the saved
    costs, and a difference would make each read all history again after the other's refresh. Codex's own logs are
    priced when they are read, so their figures are right either way. Pi and OMP costs are saved as amounts: they keep
    the price of whichever app saved them until the next price-list change or upstream merge.
  - `ModelsDevPricing.swift`: `ModelsDevCacheMemo.store` reuses an equal catalog it already holds.
  - `CodexbarApp.swift`: the last line of `applicationWillTerminate` writes the held memos.
  - Upstream's 347fc425c (lower peak memory for Claude cost refreshes) is cherry-picked ahead of the merge that will
    bring it. Take upstream's version of those lines then. The same goes for 19c598884 (no second decode of the Codex
    history after a changed save), f4ef8af2e (that history leaves memory 30 seconds after scans stop), e1cd9cf28
    (Codex weeks used up before an early reset count for the learned pace) and 7e669e329 (Settings lets go of its
    picker lists). f4ef8af2e covers the scanner's copy and `sharedCodexReport` the reports' copy, in separate stores.
- `ScreenConfettiOverlayController.swift`: `.drawingGroup()` on the confetti, so its twelve particle systems share one
  full-screen layer. Each had its own, which took about 1 GB per display while the celebration ran.
- `CodexBarSingleInstance.swift`: `relaunchedFrom`, the process ID a clean copy gets from the copy that started it. That
  copy waits for the clean one to check in with LaunchServices, so the clean one must not wait for it to exit.
- `Scripts/package_app.sh`: one line; `CODEXBAR_SKIP_WIDGET_EXTENSION=1` skips building the widget extension.
- `.github/workflows/ci.yml`: a repository guard on `changes`, `lint`, `prune-swiftpm-caches` and `lint-build-test`; the
  other jobs need `changes`, so they are skipped with it. See "Continuous integration".
- `PreferencesAboutPane.swift`: Best Dock Energy's link rows, footer and notices in place of upstream's, the icon's
  address, the rows shown while there are no updates (`TokenBarAboutUpdateRows`), the two update switches' keys and
  defaults (`TokenBarUpdates`), and no update channel. `PreferencesAcknowledgements.swift`: an optional line above the list, and a resource name for `load`.
- `PreferencesAdvancedPane.swift` (the CLI section is left out, and its help address), `KeychainPromptCoordinator.swift`
  and `DevinUsageSnapshot.swift` (documentation addresses), and `UsageStore+Accessors.swift`, `UsageStore+MenuCardModel.swift` and
  `PreferencesProvidersPane.swift` (one call each, `TokenBarUpstreamPointers.errorMessage`, that puts this app's name in
  provider errors). It renames only the phrases in `phrasesNamingThisApp`; sentences about a remote host's CodexBar,
  the shared config file or the CodexBar CLI stay. After an upstream merge, look for new errors that name CodexBar; a
  listed phrase that upstream rewords fails `TokenBarAboutTests`.
- `Sources/CodexBar/Settings/PreferencesView.swift`, `PreferencesSidebar.swift`, `PreferencesSelection.swift`: the
  `.dock` settings pane; the sidebar lists it only when `TokenBarFeatures.isEnabled`.
- `UsageStore.swift`: three stored properties, `tokenBarIsUsagePanelWatched` and `tokenBarStatusReadAt` (beside
  `adaptiveRefreshScheduledAt`) and `tokenBarPaceWarningConfirmations` (beside `predictivePaceWarningNotifiedKeys`).
- `UsageStore+ProviderStatus.swift`: one line in `refreshProviderStatus` notes when a status page was read.
- `UsageStore+AdaptiveRefresh.swift`: `requestedDelay` comes from `tokenBarAdaptiveDelay(for:)` in
  `advanceAdaptiveTimerIfEarlier` and `nextAdaptiveTimerSleepDuration`. `normalRefreshIntervalForHeuristics` is left
  alone on purpose: a shorter answer there would refresh the OpenAI web dashboard more often.
- Pace warnings: `SettingsStore.swift` calls `TokenBarPaceWarnings.noteLaunch` first in `loadDefaultsState` (before
  `refreshFrequency` is written) and uses its default in `loadNotificationDefaults`; `PredictivePaceWarnings.swift`
  asks `tokenBarConfirmsPaceWarning` before `recordObservation`; that file and `UsageStore+BackgroundRefresh.swift`
  clear the waiting readings where they clear the notified keys; `SessionQuotaNotifications.swift` asks
  `playsSoundAtOnce` whether the sound comes with the notification instead. For a model's weekly limit,
  `PredictivePaceWarnings.swift` has `modelName` on the event, in its text and identifier, and one call to
  `tokenBarWarnOfModelWeek` after the loop. One line in the loop calls `tokenBarCarryPaceWarning` before
  `reconcileSiblingWindowKeys`.
- `Sources/CodexBar/CodexbarApp.swift`, `applicationDidFinishLaunching`: a fork build calls
  `TokenBarNotificationRequest.shared.follow` in place of `requestAuthorizationOnStartup`.
- `Sources/CodexBar/AppNotifications.swift`: `agentWait`, and one branch each in `handleResponse` (which also gets the
  request's identifier) and `presentationOptions`, for the notification about a waiting agent.
- `Sources/CodexBar/StatusItem/StatusItemMenu.swift`: `onCancelTracking`, so a usage menu the Dock panel opened can
  tell a deliberate close from one nobody asked for.
- `PreferencesAboutPane.swift`, `ShareStatsCardView.swift`, `StatusItemController.swift`: `AppBrand.name` in place of
  the hard-coded app name. Also `ClaudeProviderImplementation.swift`, `CodexProviderImplementation.swift` and
  `NousProviderImplementation.swift`, whose settings subtitles are built from joined literals that no string table
  holds, so the packaging rename cannot reach them.
- `Sources/CodexBar/Resources/*.lproj/Localizable.strings` and `.stringsdict` (46 files): the fork's keys (the
  Settings → Dock pane, its widget names, the `dock_accessibility_*`, `dock_temp_*`, `dock_usage_*`,
  `dock_widget_strip_*` and `dock_widget_menu_*` strings,
  and every `dock_agents_*` string of the Orca agents section, menus, VoiceOver text and quit prompts, with their
  plurals) are added to every locale.
  `DockAgentsText.catalog` is the English source for the `dock_agents_*` keys the module uses,
  `DockAccessibilityNotice.catalog` for the `dock_accessibility_*` ones, `DockTemperatureText` for `dock_temp_*`,
  `DockUsageText.catalog` for the panel's `dock_usage_*` ones (the Settings pane's `dock_usage_width*`,
  `dock_usage_side*` and `dock_usage_panel_footer` are not in it) and `DockWidgetText.catalog` for
  `dock_widget_strip_*`, `dock_widget_menu_*` and `dock_capacity_advice_*` (the "Is this Mac enough?" sentences,
  chosen when the advice is computed); `TokenBarAgentsTextTests`, `TokenBarAccessibilityTextTests`,
  `TokenBarTemperatureTextTests`, `TokenBarUsageTextTests` and `TokenBarWidgetTextTests` keep the tables equal to
  them. These are the files
  most likely to conflict in an upstream merge; keep both sides' keys. The non-English values are unreviewed machine
  translations. Run `node Scripts/check-app-locales.mjs` after resolving.
- `Sources/CodexBarCore/Providers/Claude/ClaudeCLISession.swift`: one line in `launchEnvironment` that removes
  `AgentSessionEnvironment`'s variables (`ORCA_*`, `CLAUDECODE`, `CLAUDE_CODE_*`, `CLAUDE_PID`,
  `CLAUDE_AGENT_SDK_VERSION`, `AI_AGENT`), so no Claude CLI probe runs as part of an agent's session. This applies to
  every build, CodexBar's too. A `CLAUDE_CODE_*` setting given to the app with `launchctl setenv` no longer reaches
  the probe either.
- The same file and `ClaudeStatusProbe.swift` carry upstream pull request 5172 (not yet merged upstream), ported as
  it is with its tests: `/usage` runs in a fresh Claude process and everything printed since launch is parsed, so a
  partial redraw can no longer drop the all-models week; identity prefers `/status`. After upstream merges it, take
  upstream's version. Its CHANGELOG entry was left out.
- Credential defaults, each marked `// Best Dock Energy` and inert unless `TokenBarCredentialPolicy.isActive` (see
  "Credential and sensor defaults"):
  - `Sources/CodexBarCore/Config/CodexBarConfig.swift`, `defaultProviderConfig`: a new entry for Claude or Codex has
    the CLI source (the app and the bundled helper both build their entries there).
  - `ClaudeProviderDescriptor.swift`, `webEnrichmentAccess`: no imported cookie with the CLI source.
  - `ClaudeUsageFetcher.swift`, `loadAfterDelegatedRefresh`: no `claude` started to renew a token.
  - `ClaudeOAuthCredentials.swift`: no token-endpoint call, at the expired `.codexbar` credential and again in
    `refreshAccessTokenCore`.
  - `UsageStore+CodexResetCredits.swift`: no saved-token fetch of reset credits with the CLI source.
  - `SettingsStore+ProviderDetection.swift`: first-launch detection writes `enablementAfterDetection` (one loop in
    place of the four writes, in its own `applyDetectedProviders`), asks `tokenBarUserHasChosenProviders` before it
    looks, and ends in `tokenBarFinishDetection` instead of setting `providerDetectionCompleted`.
  - `GeminiProviderImplementation.swift` and `AntigravityProviderImplementation.swift`: the warning on the usage
    source row.
  - `AntigravityCredentialRetirement.swift`, `AntigravityProviderDescriptor.swift` (`configNormalizer`) and
    `CodexBarConfigMigrator.swift`: saved Antigravity sign-ins are kept.
  - `SettingsStore.swift`: an existing config is not consent for OpenAI cookies, and is not rewritten.
  - `ClaudeProviderImplementation.swift` and `CodexProviderImplementation.swift`: the warnings on the source and
    cookie rows.
  - `UsageStore+MenuCardModel.swift`, `PreferencesProvidersPane.swift` and `ClaudeUIErrorMapper.swift`: the install
    notice and the expired sign-in message.
- `Sources/CodexBar/Resources/*.lproj/Localizable.strings` also holds the `tokenbar_*` keys for those.
- `AGENTS.md`: the Best Dock Energy fork section.
- `Sources/CodexBar/Resources/*.lproj/Localizable.strings` also hold the `tokenbar_about_*` keys. Their values must
  never contain "CodexBar": the packaging would rename it, so the sentences take the upstream name as an argument.
- `README.md`: the fork notice at the very top, with the icon (`docs/token-bar-icon.png`). Everything below it is
  upstream's README, unchanged. GitHub shows `.github/README.md` (the fork's public README) in preference to it.
- Fork-only public files, no upstream counterpart: `.github/README.md`, `PRIVACY.md`, `SECURITY.md`,
  `docs/release-notes/`. Keep `PRIVACY.md` accurate when a change adds a host, a file read or a permission; the
  in-app About links to it (`ProjectLinks.tokenBarPrivacy`).
- `.gitignore`: `Best Dock Energy.app/` and exported signing identities (`*.p12`, `*.pfx`).
- `Sources/CodexBarCore/Providers/Claude/ClaudeOAuth/ClaudeOAuthKeychainPromptMode.swift` and
  `ClaudeOAuthCredentials.swift`: a rebranded build declares its defaults domain in Info.plist
  (`CodexBarDefaultsDomain`). Without this the app saves Claude sign-in consent in its own domain but reads it
  from CodexBar's. The declaration counts only when it equals the bundle identifier of the app that holds the
  real, symlink-resolved executable, and never for identifiers in upstream's namespace; the launch path cannot
  select it. The consent revocation marker deliberately stays in `com.steipete.codexbar` for every build,
  because it guards a Keychain cache all builds share.

## Build and test

Full Xcode is required for the app target (the SwiftUI macro plugins are not in Command Line Tools).

```bash
swift build --disable-sandbox --product CodexBar      # the app, debug
Scripts/tokenbar_dock_test.sh                         # the module's tests; also works without Xcode
Scripts/tokenbar_app_test.sh --jobs 4                 # the app tests GitHub runs; arguments go to swift build
swift run --disable-sandbox TokenBarDockDemo          # panels with sample usage; see the file header for flags
```

Both test scripts remove the settings files their tests leave in `~/Library/Preferences`
(`Scripts/tokenbar_test_run.py`): only files that appeared during the run and are named after a test suite plus a UUID,
and none while another run of these tests is active. `CODEXBAR_TEST_PREFERENCES=<folder>` makes them tidy that folder
instead and leaves the real one alone. A plain `swift test` tidies nothing.

With only Command Line Tools installed, add `--build-system native` to the `swift run` line. The demo's
`--dock-tile-size N` previews another Dock size on the Dock's real edge, bottom or side; it prints the panel
frames once the first layout has settled. Use `--weekly-only-claude` to preview an omitted session limit
beside a Codex session with 21% remaining.

`swift run --disable-sandbox TokenBarDockDemo --readme-image docs/screenshots/dock-panels.png` draws the README's
picture again (`Sources/TokenBarDockDemo/ReadmeImage.swift`): the panels' real drawing with made-up figures and
fictitious providers. It opens no window and reads no screen, Dock, sensor or calendar. Keep it that way: no provider
logo, desktop or real name belongs in that picture.

`Scripts/install_lint_tools.sh` installs the pinned `swiftformat` and `swiftlint` into `.build/lint-tools/bin`. The
fork's code is formatted with that SwiftFormat; run both on the files you touch.

## About, notices and upstream pointers

**Settings → About** in a Best Dock Energy build links to [the repository](https://github.com/meerkatmonster/best-dock-energy) and
[its issues](https://github.com/meerkatmonster/best-dock-energy/issues), the [privacy statement](https://github.com/meerkatmonster/best-dock-energy/blob/main/PRIVACY.md) and the
[licence](../LICENSE) on GitHub, says "Based on CodexBar by Peter Steinberger (MIT)"
with a link to upstream, and ends with the two copyright lines and a not-affiliated statement. Upstream's website,
Twitter and email links are not shown. The icon opens the repository. Other builds keep upstream's About pane.
Under **Updates** it says that Best Dock Energy does not update itself or look for new versions, and **See the latest
version** opens <https://github.com/meerkatmonster/best-dock-energy/releases/latest> in the browser; the app itself asks
nothing. The two strings, `tokenbar_about_no_self_update` and `tokenbar_about_latest_version`, are in all 23 locales.

**Acknowledgements** (from About) shows "Best Dock Energy changes © 2026 the Best Dock Energy contributors", then CodexBar's whole
MIT licence, a conservative
[ccusage credit](https://github.com/ryoppippi/ccusage/blob/7c35dbcba051ef1e7e7794a2c244e3d9b5ad130d/LICENSE)
for cost scanner inspiration (pinned in `Resources/TokenBar/Licences/ccusage.txt`), then upstream's list of
third-party components (`Sources/CodexBarCore/Resources/Acknowledgements.json`).
The same texts are one plain file, `Sources/CodexBar/Resources/TokenBar/THIRD_PARTY_NOTICES.txt`, which upstream's
resources copy puts in `Contents/Resources/TokenBar/`; packaging refuses a bundle without the current one. The final ZIP
and DMG also carry that file and the repository `LICENSE` as `LICENSE.txt` beside the stapled app.
Keep the fork copyright line in `LICENSE` in sync with `APP_NAME` when renaming.

After an upstream merge that changes `Package.resolved`, `LICENSE` or vendored code:

```bash
python3 Scripts/acknowledgements.py --write      # upstream's generator, from the pinned sources (network)
Scripts/tokenbar_notices.py                      # Best Dock Energy's two files, from LICENSE and the above (offline)
```

`tokenbar_notices.py` also compares each SwiftPM package's notices with its licence files in `.build/checkouts`,
when they are there; `--check` fails if either file is out of date.

**Export.** These are the facts found in the source; they are not a legal classification. Best Dock Energy uses only
standard cryptography. Sparkle's vendored Ed25519 is used solely to verify update signatures, and Best Dock Energy builds
disable updates (packaging removes the feed and key). CommonCrypto (PBKDF2 and AES) decrypts local browser cookies
only when the user opts in to cookie import. Elsewhere, SHA-256 and HMAC from CryptoKit and Swift Crypto (which uses
CryptoKit on macOS) sign provider API requests and hash local identifiers. No custom cipher, proprietary algorithm or
other TLS stack was found. The source is publicly available on
[GitHub](https://github.com/meerkatmonster/best-dock-energy); a public download should be published with its exact release
source and dependency pins. EAR [§734.3(b)(3)](https://www.ecfr.gov/current/title-15/section-734.3),
[§734.7](https://www.ecfr.gov/current/title-15/section-734.7) and
[§742.15(b)](https://www.ecfr.gov/current/title-15/section-742.15) cover publicly available encryption source code;
because no non-standard cryptography is used, no notification under §742.15(b) is believed to be required. Counsel
should confirm this before relying on it.

**Where upstream points at CodexBar**, a Best Dock Energy build does this instead:

| Upstream | Best Dock Energy |
| --- | --- |
| Homebrew updater for CodexBar's cask (`brew upgrade --cask codexbar`) | Never used, wherever the app is installed |
| Settings → Advanced → Install CLI (links `codexbar` into `/usr/local/bin`) | Not shown. A link made earlier is left as it is; the CLI is `Contents/Helpers/CodexBarCLI` |
| Help menu, Keychain prompt, CLI and Devin documentation links | The fork's copies of the same files on its `main` |
| "Update CodexBar or report this" in some provider errors | Names Best Dock Energy. Report problems in the fork's issues |
| The exported pasteboard type described as "CodexBar menu bar layout token" | Description renamed by the packaging |

Technical names that people do not see are unchanged: the `CodexBar` executable and helpers, `com.steipete.*`
identifiers, shared config folders and the HTTP `User-Agent`. The addresses and the build gate are in
`Sources/CodexBarCore/TokenBar/ProjectLinks.swift`.

## Provider icons

A Best Dock Energy build shows two companies' official logos, each the unmodified file from the company's own kit,
only to identify that company's providers. Every other provider gets rounded initials (`TokenBarMonogram`).
Upstream CodexBar builds keep upstream's artwork, unchanged. This is compliance engineering, not legal advice; see
the open questions at the end.

Provider logos are used only to identify each provider's usage. Best Dock Energy is not affiliated with or endorsed
by these companies, and any logo will be removed promptly on request.

| Provider | Shown with | Why |
| --- | --- | --- |
| Codex, OpenAI API | OpenAI's Blossom, black on light, white on dark | Allowed by OpenAI's brand guidelines, below |
| Claude, Claude Platform | Anthropic's Claude symbol (the Spark), its single Clay colour on light and dark | The owner's decision, without Anthropic's prior approval; see "Anthropic" below |
| Azure OpenAI | Initials | Microsoft's service, not OpenAI's; the Blossom would misidentify it |
| Every other provider | Initials | Not reviewed; the earlier audit found no clear grant |

**Files** (in `Sources/CodexBar/Resources/TokenBar`, byte for byte as downloaded; the CLI embeds the same bytes in
`Sources/CodexBarCLI/TokenBarOfficialLogoData.swift`, and a test compares them):

| File | SHA-256 |
| --- | --- |
| `OAI_OpenAI-Blossom_Black.svg` | `75c1e9fffa5e8c437bec1d67197a73992bca45d166c6ff23215185dea8fae92a` |
| `OAI_OpenAI-Blossom_White.svg` | `01d158767c4eec0e47bd617e67759c33da0accd1438be1a8d29dfdb99ce87285` |
| `Claude_Spark_Clay.svg` | `6d53db4be375e899c937c26cf16684a80d6e869b1928d72b37748bef2560e219` |

Source: the "OpenAI logos" download on [openai.com/brand](https://openai.com/brand/),
`https://assets.ctfassets.net/kftzwdyauwt9/1HZOG40P2AQ264b9J2jklX/c16adce3ceff2f2c98669a1c5e100dd9/OpenAI-logos.zip`
(SHA-256 `d47eeb3df0690c346c865255ea8f254998b1eaad295b8dd37645001b2c29d521`), `SVGs/` folder, retrieved
16 December 2026. The Codex kit on the same page
(`Codex-logos.zip`, SHA-256 `bcc5ae83a178a16f1a38e6f494bc53df98af9de629ea5c13f25a084a70be1f6e`) holds only the
Blossom-and-wordmark lockup, too wide for an icon slot, so it is not used.

**What OpenAI's page says** (quoted 16 December 2026): "The Blossom can be used on its own in contexts that call
for a standalone symbol." "Do use the logo only when it directly relates to OpenAI services." "Do use the logo
exactly as provided and acknowledge that it belongs to OpenAI." "The required clear space is built into every logo
file. Do not remove or crop it. Always place the complete logo file." "Don't apply unapproved colors, textures or
effects to the logo." "Don't misrepresent your relationship with OpenAI, imply endorsement, or confuse users about
sponsorship." "Don't use the logo more prominently than your own or in unrelated contexts." "Don't incorporate the
logo into your own branding." Its usage terms add: "You may not alter the OpenAI trademarks in any manner,
including … changing the proportion, color or shape."

**Exception, by the owner's decision on 16 December 2026:** drawn as a complete file, the Blossom's built-in
clear space (about half the file) left the mark roughly 8 pixels wide in the Dock panel, unreadable on a
standard-resolution display. The owner chose to draw the file 1.9 times larger (`TokenBarProviderIcon.markScale`),
so the mark fills its slot like the Claude symbol and the file's clear space is cut off at the slot's edge. This
departs from OpenAI's "Do not remove or crop it. Always place the complete logo file." The artwork is
otherwise unchanged (no recolouring, reshaping or effects). To follow OpenAI's rule exactly again, set the
Blossom's `markScale` back to 1.

**How the code follows that:**
- `TokenBarProviderIcon` loads each file only if its SHA-256 matches, otherwise falls back to initials, and draws
  the whole file scaled uniformly (see the size exception below). The image is a `TokenBarOfficialLogoImage`, never a
  template, so no view can tint it; it draws the kit's black file in a light appearance and the white file in a
  dark one. The menu switcher leaves it untinted, the Dock panel does not fade it with an out-of-date row, and
  Usage & Spend does not zoom it.
- The menu bar item, which stands in for the app itself, always shows initials: a provider's logo there would be
  more prominent than Best Dock Energy's own identity. No provider logo appears in the app icon, the README, the
  social banner or any marketing image.
- The web dashboard (`codexbar serve`) shows the black or white file as a plain image, not the tinted mask other
  providers use.
- Notices, the README and Settings → About say "Claude is a trademark of Anthropic, PBC.", that the OpenAI logo
  belongs to OpenAI and that OpenAI and Codex are trademarks of OpenAI, with the existing non-affiliation statement.

**Anthropic.** [Anthropic's trademark guidelines](https://www.anthropic.com/legal/trademark-guidelines) (effective
1 August 2024, read 16 December 2026) say: "You may only use our trademarks as specifically permitted by us and only
in materials we approve beforehand." They also forbid alterations "(changes to color, font, proportion, or
otherwise)", ask for "a reasonable space" around the mark, and say "Do not use a trademark symbol with the
trademarks." The brand-guidelines file in `github.com/anthropics/skills` is Anthropic's internal style guide, not a
licence. The guidelines therefore require Anthropic's prior approval for this use, and none has been obtained. On
16 December 2026 the owner, told this, chose to ship the Claude logo without it.

The file: the plain Claude symbol from the [press kit](https://www.anthropic.com/press-kit), which redirects to
`https://assets.claude.com/ae59ca4ca194dac9c9dc3bc78c5829468cb0e8af.zip` (SHA-256
`c68ac92df86c825f95177e24016fcc9a8863a3fd4ca344fe6f0700b2c1e07151`), at
`Anthropic media resources/Anthropic logos/Claude logos/3 Claude Spark/SVG/Claude Spark - Clay.svg`, retrieved
16 December 2026 and saved as `Claude_Spark_Clay.svg` (only the name changes: spaces do not suit resource names or
dashboard URLs). The kit has the symbol in Clay (`#D97757`) only, so the same file is drawn on light and dark
backgrounds; the wordmark logos and the app-icon tiles in the kit are not used. It is drawn whole, untinted, with
the same handling as the OpenAI logo above, and no trademark symbol is added.

**Removing a logo.** Delete its files from `TokenBarOfficialLogo.allFiles` (and its case from `logo(for:)`), the
resources and `TokenBarOfficialLogoData.swift`: SHA-checked loading then finds nothing and the provider's monogram
takes over automatically, and packaging rejects the file if it is left in the app. Do this promptly when a company
asks.

**Open questions for the owner or counsel:** whether OpenAI's general guidelines count as the express
authorisation its usage terms require ("solely for the purposes expressly authorized by OpenAI"), or whether
partnercomms@openai.com should confirm; whether the disabled-card dimming in the web dashboard and the system's
dimming of disabled menu items count as an "effect"; and the exposure from using the Claude logo without the
approval Anthropic's guidelines require (whether nominative use covers it is a question for counsel).

## The icon

Best Dock Energy's icon is **The Regular**: a smiling gold coin on a red leather bar stool under a spotlight, on a plum
squircle. Its source is `Resources/TokenBar/AppIcon/TokenBar.svg`; edit that, then run `Scripts/tokenbar_icon.sh`,
which draws it with AppKit (no other tools) and rewrites:

- `Resources/TokenBar/AppIcon/BestDockEnergy-1024.png` and `TokenBar.icns` (16, 32, 128, 256 and 512 pt at @1x and @2x,
  through `iconutil`);
- `docs/token-bar-icon.png` (256 px, shown in the README's fork notice);
- `docs/social-preview.png` (1280×640, the repository's social preview on GitHub: Settings → General → Social
  preview; GitHub has no API for it, so upload it by hand after it changes).

Upstream's `Icon.icon`, `Icon.icns` and `Sources/CodexBar/Resources/Icon-classic.icns` are left untouched so
upstream merges stay clean. `Scripts/package_tokenbar.sh` instead copies `TokenBar.icns` over both
`Contents/Resources/Icon.icns` (the bundle icon, `CFBundleIconFile` = `Icon`: Finder, Launchpad, notifications,
System Settings and `NSApp.applicationIconImage`) and `Contents/Resources/Icon-classic.icns` (which
`CodexBarApp.configureAppIconForMacOSVersion` loads as `NSApp.applicationIconImage` before macOS 26), and checks
both by hash before publishing. The About pane and the Settings sidebar draw `NSApp.applicationIconImage`, so they
show it too. The menu bar icon is drawn in code and does not change; Best Dock Energy has no Dock icon (`LSUIElement`).

## Package and install

```bash
Scripts/package_tokenbar.sh release
```

The argument is `debug` or `release` (the default); anything else is refused before any work starts.

This wraps upstream's `Scripts/package_app.sh`, then rebrands the result as `Best Dock Energy.app` in the repository
root: bundle identifier `io.github.meerkatmonster.BestDockEnergy`, the newest release's version (see "Version and build number" below), its own
app-group prefix, the `TokenBarFeatures`
marker, no widget extension, no test or widget resource bundles, no update feed or update key unless given our own (see
"Signed updates"), and user-facing
"CodexBar" text renamed in every language. The rename also catches the name right next to Chinese, Japanese or
Korean text, in hyphenated compounds ("CodexBar-owned") and in the Swedish genitive ("CodexBars"). Technical
names such as `CodexBarCLI`, `CodexBar_CodexBarCore`, `CodexBar.app`, paths and repository URLs are left alone.

Upstream's pipeline runs except for the widget extension, which the rebrand would remove: packaging sets
`CODEXBAR_SKIP_WIDGET_EXTENSION=1`, so neither `xcodegen` nor the widget's `xcodebuild` run is needed. Before that a build
took about 11–12 minutes on an Apple-silicon laptop. It needs full Xcode
and `python3`; it runs `Scripts/verify_packaged_app_launch.sh`, which starts
the packaged binary several times in a sandbox with a throwaway home folder (with `SWIFT_TESTING=1`, so no panels
appear and nothing is requested); and it leaves an upstream-branded `CodexBar.app` in the repository root, which
`TOKENBAR_SKIP_BUILD=1` can reuse.

The rebrand and signing happen in a staging directory under `.build`. Only after the staged bundle passes every
check does it replace `Best Dock Energy.app` in a single atomic swap, so a failed or interrupted run leaves the previous
package untouched. The checks are: a strict deep signature verification, the designated requirement (bundle
identifier and certificate fingerprint), the Info.plist postconditions (bundle identifier, version, build,
`CodexBarDefaultsDomain`, `CodexBarTeamID`, the icon file, the Calendar and Apple Events usage descriptions,
`TokenBarFeatures`, automatic updates off, and no update feed or key with automatic checks off, or exactly the feed and
key packaging was given), no `*Tests.bundle`
or widget resource bundle left in the app, the signed entitlements, the Hardened Runtime and timestamp when a Team
ID signs, both icon files, and the licence notices. `NSHumanReadableCopyright` names the Best Dock Energy contributors and
Peter Steinberger, and the exported type's description is renamed. The app's name is `APP_NAME` in the script, which
the notices script reads too. Only `Localizable.strings`, `Localizable.stringsdict` and
`InfoPlist.strings` (upstream's translated permission texts, which override Info.plist's) in the app's
own resource bundles are renamed; packaging stops if any `InfoPlist.strings` still names CodexBar; symlinks and paths that resolve elsewhere are skipped, each table is validated
after parsing, and each file is replaced atomically.

The default signer is the local self-signed **Token Bar Dev** identity in the login keychain. Set
`TOKENBAR_IDENTITY` to an exact certificate name or its 40-character SHA-1 fingerprint; a name must match exactly
one fingerprint, and the script stops if two certificates share it. A matching certificate that cannot sign
(expired, revoked) is reported with the reason `security find-identity` gives, not as missing.
A stable signature lets Keychain and Accessibility grants survive rebuilds. `TOKENBAR_IDENTITY=-` selects
ad-hoc signing.

### Signing on your own Mac

The public downloads are signed with the owner's Developer ID (see "GitHub Releases"). A Mac that builds its own copy
signs it with its own identity:

- **An Apple Development identity**, if you are in the Apple Developer Program: Xcode creates one
  ("Apple Development: <name> (<ID>)") under Settings → Accounts. It has a Team ID, so the package gets the Hardened
  Runtime (below).
- **A self-signed certificate.** In Keychain Access choose Keychain Access → Certificate Assistant →
  Create a Certificate, name it `Token Bar Dev`, set Identity Type to Self-Signed Root and Certificate Type to
  Code Signing, and create it in the login keychain. The packaging script then finds it by name. Because the
  signature stays the same across rebuilds, the Accessibility and Keychain permissions you grant survive them.
- **Ad-hoc signing.** `TOKENBAR_IDENTITY=- Scripts/package_tokenbar.sh release` needs no certificate, but macOS
  treats every rebuild as a new app and asks for the permissions again.

All three run unchallenged only on the Mac that built them, and the script says so: anything but a Developer ID
identity prints "local build; not for public distribution; Gatekeeper on other Macs will block it until it is
signed with Developer ID and notarized". Never commit an exported identity (`.p12`); `.gitignore` excludes them.

Codesign uses the identity's private key once per piece of code (about twenty times), so with a real identity
macOS asks to allow `codesign` to use the key; choose **Always Allow** on the first prompt to avoid the rest.

### Team ID and the Hardened Runtime

The Team ID is read from the identity's certificate: its subject's organizational unit (OU), which Apple sets to
the team. (The parenthesised ID in an Apple Development name is the person's, not the team's.) Only the public
certificate is read (`security find-certificate`), so this never touches the private key. Only identities Apple
issues have one: names starting `Developer ID Application:`, `Apple Development:`, `Apple Distribution:` or
`Mac Developer:`. `TOKENBAR_TEAM_ID` may name it instead; the script stops if it disagrees with the certificate, or
if the identity has no Team ID (self-signed or ad-hoc). After signing, the team codesign actually recorded must be
that team.

With a Team ID, every piece of code is signed with `--options runtime` (the Hardened Runtime) and `--timestamp` (a
secure timestamp from Apple, which needs the network; `TOKENBAR_TIMESTAMP=0` skips it for offline builds). Nothing
is signed with `--deep`. The order, nested code first:

1. any other Mach-O file in `Contents/Helpers` or `Contents/Frameworks` (none today; a nested bundle other than
   Sparkle stops the script, because it would need its own order);
2. Sparkle: `Autoupdate`, `Updater` and `Updater.app`, the `Downloader` and `Installer` XPC services, the
   framework binary, its version directory and the framework;
3. `CodexBarCLI`, `CodexBar_CodexBarCore.bundle`, `CodexBarClaudeWatchdog`, and `TokenBarPauseHelper` (with
   its own identifier, `<bundle id>.pause-helper`);
4. the app, with the entitlements below.

The checks then confirm the Hardened Runtime flag on the app and on every nested binary, and the secure timestamp
on the app. Without a Team ID nothing changes from before: no Hardened Runtime, no timestamp, and only the app
group entitlement. (The self-signed Token Bar Dev certificate has no Team ID, and with `--options runtime`
library validation makes dyld refuse the embedded Sparkle framework before `main`: "mapping process and mapped
file (non-platform) have different Team IDs".)

**Entitlements with a Team ID**, the minimum the Hardened Runtime needs. Upstream's Developer ID build
(`Scripts/package_app.sh`, used by `Scripts/sign-and-notarize.sh`) signs only the app group (plus iCloud keys that
need its provisioning profile); Best Dock Energy adds two for its own features:

| Entitlement | Why |
| --- | --- |
| `com.apple.security.application-groups` = `<TEAMID>.com.steipete.codexbar` | The group `AppGroupSupport` derives from the signature's team, as upstream signs it. |
| `com.apple.security.personal-information.calendars` | The Calendar widget reads EventKit (`DockCalendar.swift`); the Hardened Runtime blocks calendar access without it, whatever the user allows. |
| `com.apple.security.automation.apple-events` | Opening a terminal to run a command (`TerminalLauncher`) sends AppleScript to Terminal, iTerm or Ghostty. The packaging also adds `NSAppleEventsUsageDescription`, which macOS needs before it will ask the user (for teamless builds too). |

Not needed:

- `com.apple.security.cs.disable-library-validation`: every nested binary is signed by the same team. The only
  other libraries loaded are Apple's (`dlopen` of IOKit for temperatures and of Security), which library
  validation always allows.
- `com.apple.security.cs.allow-jit` and `allow-unsigned-executable-memory`: nothing generates code. QuickJS (the
  provider-plugin TypeScript transpiler) is a bytecode interpreter compiled into the app, and JavaScriptCore
  (`JSContext`, the plugin runtime) runs without its JIT in a hardened process, as in upstream's Developer ID
  builds, which carry neither entitlement.
- `com.apple.security.cs.allow-dyld-environment-variables`: nothing sets `DYLD_*`. (`LSEnvironment`'s
  `MallocLargeCache` is a libmalloc setting, and upstream ships it under the Hardened Runtime.)
- Nothing for the pause engine or the Dock: it signals processes and reads them through libproc and the
  Security framework's `SecCode`, never task ports; Accessibility is a privacy grant, not an entitlement.
- No network entitlement (Best Dock Energy is not sandboxed), and none on the helpers. Sparkle's XPC services lose their
  own entitlements when upstream's packaging re-signs them; they are for sandboxed apps, and Best Dock Energy is not one.

**The two identity kinds.** `Developer ID Application` is the release identity: with it, and only with it,
`TOKENBAR_NOTARIZE=1` notarizes and staples the build (see "Share a build"). It is off by default; a Developer ID
build without it prints that it is not notarized. `Apple Development` is for local builds: hardened and
team-signed, but not for distribution.

**Changing identity changes the app's signature.** macOS keys the Accessibility, Calendars and Automation grants
(and Keychain item access) to the designated requirement, which names the certificate, so after the first build
with a new identity:

- grant Accessibility again (Best Dock Energy asks; see "Accessibility and re-signing" below);
- Calendars: `tccutil reset Calendar io.github.meerkatmonster.BestDockEnergy`, then allow it when the Calendar widget asks;
- Automation (Terminal) is asked for on the first terminal launch;
- Keychain items Best Dock Energy created may ask once more; choose Always Allow.

**The app group.** With a Team ID the group becomes `<TEAMID>.com.steipete.codexbar` instead of
`TOKENBAR01.com.steipete.codexbar`, and its container changes with it. Nothing needs to move: Best Dock Energy keeps its
settings in its own defaults domain and its history in `~/Library/Application Support/Best Dock Energy/`. The group holds
only what upstream mirrors for its widget, which Best Dock Energy removes: `widget-snapshot.json`, the widget's chosen
provider, provider accent colours (copied from `config.json`), and a copy of **Disable Keychain access**, which
the app reads from its own defaults first and writes to both. Each is rewritten on first launch. The old
`~/Library/Group Containers/TOKENBAR01.com.steipete.codexbar` can be deleted.

`TOKENBAR_SKIP_BUILD=1` reuses the repository's `CodexBar.app`, or a bundle at `TOKENBAR_INPUT_APP`; it accepts
only `0` or `1`, and the configuration argument then has no effect (the script says so). Before
re-signing, the script verifies the input's existing code seal, its CodexBar bundle metadata, and that the app,
helpers, and Sparkle executables are Mach-O files of the expected type. An ad-hoc seal proves integrity, not
origin, so use a build you made. Use an input built by `package_tokenbar.sh` or with `TOKENBAR_PACKAGE=1`.
A normal upstream CLI embeds logos and will fail packaging. The script removes all loose and nested provider
artwork and replaces the nested classic app icon in the staged copy. Upstream resource files stay in the tree.
The only logos it keeps are the official files listed in `TokenBarOfficialLogo.swift` (see "Provider icons"): each
must match its SHA-256, every one must be in `CodexBar_CodexBar.bundle`, and any other SVG, or any image or PDF named
like a logo or provider, fails the package.

`TOKENBAR_BUNDLE_ID` accepts two or more dot-separated components of ASCII letters, digits, and hyphens, each
starting with a letter. Identifiers under `com.steipete` (any case) are refused: they belong to CodexBar, would
share its preferences and LaunchServices identity, and the runtime ignores `CodexBarDefaultsDomain` there. An
identifier that contains `.debug` anywhere (`dev.tokenbar.debugger` included) gets the debug app group, because
that is how `AppGroupSupport` recognises debug builds. `TOKENBAR_VERSION` and
`TOKENBAR_BUILD` accept one to three dot-separated decimal components (defaults below). `TOKENBAR_GROUP_PREFIX`
accepts ten
uppercase ASCII letters or digits. The script signs exactly the app group the runtime (`AppGroupSupport`) derives
for the packaged bundle: the signature's Team ID, or `TOKENBAR_GROUP_PREFIX` for a teamless signature, then
`.com.steipete.codexbar`, plus `.debug` when the bundle identifier contains `.debug`; `CodexBarTeamID` in
Info.plist names the same team or prefix. Whether macOS grants a teamless signature that group container is not
verified.

`Scripts/test_package_tokenbar.sh` exercises the checks against a synthetic bundle with stubbed `codesign`,
`security`, and `otool`, so it needs no certificate and makes no Keychain access. Its certificates are generated
with `openssl`. It covers the Team ID path (runtime and timestamp flags, entitlements, signing order,
`TOKENBAR_TIMESTAMP=0`, disagreeing Team IDs), the teamless path, the identity-kind notes, the icon, the version
defaults (never older than the newest file in `docs/release-notes`), our own update feed, the skipped widget build, and
notarization with stubbed `xcrun`, `spctl` and `hdiutil` (accepted, rejected with its log, stapling,
Gatekeeper's verdict, and the zip and disk image). It sends nothing to Apple.

### Install

Quit any running Best Dock Energy first. Its process is named `CodexBar`, so stop it by path (this leaves an official
CodexBar running):

```bash
pkill -f "Best Dock Energy.app/Contents/MacOS/CodexBar" || true
ditto "Best Dock Energy.app" "/Applications/Best Dock Energy.app.new" &&
  rm -rf "/Applications/Best Dock Energy.app" && mv "/Applications/Best Dock Energy.app.new" "/Applications/Best Dock Energy.app"
env -i HOME="$HOME" USER="$USER" LOGNAME="$LOGNAME" PATH=/usr/bin:/bin:/usr/sbin:/sbin \
  /usr/bin/open "/Applications/Best Dock Energy.app"
```

The `env -i` launch gives Best Dock Energy the same clean environment a Dock launch does. A plain `open` passes on the
shell's environment, and from an Orca agent's shell that gets Best Dock Energy ended with the agent's session (see "Things
that will surprise you"). Best Dock Energy relaunches itself when that happens, but the clean launch avoids the extra start.

On a first install the `rm` has nothing to remove. If Best Dock Energy is set to open at login, the login item follows
the bundle path, so keep it in `/Applications`.

### First launch

macOS asks a fresh install for nothing until the user has chosen something:

- **Accessibility**, so the panels can follow the Dock's ends as it grows and shrinks. One window explains it first and
  the system prompt follows only **Allow**. Without it the panels park in the screen corners and say why; allow it
  later from a panel's right-click menu or Settings → Dock. See "Accessibility and re-signing" below.
- **Notifications**, for quota warnings and resets, when the first alert is due or the user turns one on. Declining
  changes nothing else.
- **Calendars** (full access) is not asked for at launch, although the Calendar widget is on by default. The widget
  shows "Allow access"; choose **Allow Calendar Access…** in its menu.

A Keychain prompt for Claude Code's credentials appears only if you choose a source that reads them, and then only on
a manual refresh (see below). macOS asks for Screen Recording or Accessibility for your terminal only when you use
the verification tool.

### Uninstall and where Best Dock Energy keeps data

If agents are paused, choose **Resume All Agents** first: deleting the app or its folder while they are frozen can
leave them frozen. Then quit Best Dock Energy (as above) and remove what you no
longer want. If you built it yourself, note its Team ID
before deleting the app (`codesign -dv "/Applications/Best Dock Energy.app" 2>&1 | grep TeamIdentifier`): it names the app
group container.

| What | Where |
| --- | --- |
| The app | `/Applications/Best Dock Energy.app` |
| Settings, and which failed agents you cleared | `~/Library/Preferences/io.github.meerkatmonster.BestDockEnergy.plist`; run `defaults delete io.github.meerkatmonster.BestDockEnergy` so the preferences daemon forgets them too |
| Capacity, temperature and agent-peak history, pause journal | `~/Library/Application Support/Best Dock Energy/` (`*.unreadable.json` is a history file that could not be read whole; `paused.json`, its backup and the owner and helper records exist only while agents are paused; `pause.lock` and `pause-helper.lock` are empty lock files) |
| Click trace | `~/Library/Logs/Best Dock Energy/` |
| App group container | `~/Library/Group Containers/TOKENBAR01.com.steipete.codexbar` (your Team ID in place of `TOKENBAR01` when a team signed it) |
| Web cache, cookies and storage macOS keeps for the app | `~/Library/Caches/io.github.meerkatmonster.BestDockEnergy/`, `~/Library/HTTPStorages/io.github.meerkatmonster.BestDockEnergy/`, the cookie file `io.github.meerkatmonster.BestDockEnergy.binarycookies` beside that folder (only once a provider has set a lasting cookie) and, once OpenAI web extras were used, `~/Library/WebKit/io.github.meerkatmonster.BestDockEnergy/` |
| Permissions | `tccutil reset Accessibility io.github.meerkatmonster.BestDockEnergy` and `tccutil reset Calendar io.github.meerkatmonster.BestDockEnergy` |

These are shared with CodexBar, because Best Dock Energy runs CodexBar's own code; delete them only if CodexBar is not
installed either: `~/.config/codexbar/` (provider config), `~/.codexbar/` (an older config, and Antigravity's session
and sign-in), `~/Library/Application Support/CodexBar/` (account snapshots, with email addresses, and managed Codex
homes), `~/Library/Application Support/com.steipete.codexbar/` (usage history), `~/Library/Caches/CodexBar/`,
`~/Library/Logs/CodexBar/`, and Keychain items whose service is `com.steipete.CodexBar` or
`com.steipete.codexbar.cache`. If you packaged with a custom `TOKENBAR_BUNDLE_ID`, use it in place of
`io.github.meerkatmonster.BestDockEnergy` above.

## Share a build

One command makes a Developer ID–signed, notarized and stapled app and the download to send someone:

```bash
ARCHES="arm64 x86_64" \
TOKENBAR_IDENTITY="Developer ID Application: <name> (<TEAMID>)" \
TOKENBAR_NOTARIZE=1 TOKENBAR_NOTARY_PROFILE=tokenbar-notary \
TOKENBAR_DMG=1 \
Scripts/package_tokenbar.sh release
```

It writes `dist/BestDockEnergy-<version>.zip` (the stapled app) and, with `TOKENBAR_DMG=1`, `dist/BestDockEnergy-<version>.dmg`
(the app beside an Applications link), and prints each file's SHA-256. `ARCHES` makes a universal app, for Intel and
Apple-silicon Macs; without it the app runs only on the kind of Mac that built it.

**Set up once:**

- A **Developer ID Application** identity, with its private key, in the login keychain
  (`security find-identity -v -p codesigning` lists it; its SHA-1 fingerprint also works as `TOKENBAR_IDENTITY`).
- A **notarytool keychain profile**: `xcrun notarytool store-credentials tokenbar-notary --apple-id <apple-id>
  --team-id <TEAMID>`, which asks for an app-specific password.
- What any package needs (see "Package and install"), a network connection, and a full (not shallow) git clone.

**Committed files only.** With `TOKENBAR_NOTARIZE=1` packaging stops while `git status` lists a changed or untracked file,
before and again after the build, because the download names the commit it was made from. `package_app.sh` also marks a
build of uncommitted changes (`CodexGitCommit` ends in `-dirty`), so `TOKENBAR_SKIP_BUILD=1` cannot reuse one for a
download. Local packages are not affected.

**What it does:** after the usual signing and checks, it zips the app with `ditto`, submits it with `xcrun notarytool
submit --wait`, staples and validates the ticket, and requires `spctl -a -t exec -vv` to answer "accepted" with
source "Notarized Developer ID". The disk image is then made with `hdiutil` from the stapled app in the ULMO (LZMA)
format, which macOS 10.15 and later open (the app needs macOS 14) and which is smaller than UDZO, signed with the
same identity, notarized, stapled and assessed too. If Apple rejects a submission, the script prints
`notarytool log` for it and stops. Any failure leaves the previous `Best Dock Energy.app` and `dist/` as they were; add
`TOKENBAR_SKIP_BUILD=1` to try again without rebuilding.

### GitHub Releases (Best Dock Energy only)

**Keep Developer ID and notarization credentials on the signing Mac** and leave the Actions signing secrets unset. The
owner runs the following in a fresh full checkout of the reviewed, already pushed fork main commit, with reviewed
`docs/release-notes/<version>.md` committed and `tokenbar-ci.yml` green for that commit. Use full Xcode, Rosetta, a local
notarytool profile and GitHub CLI authenticated to github.com with release write access to this fork. Set
`TOKENBAR_VERSION` to the version, `TOKENBAR_IDENTITY` to the local certificate fingerprint and `TOKENBAR_NOTARY_PROFILE`
to the existing local profile name in the shell. Never put credentials in the notes.

**First remove the "next version" notes.** While `main` is ahead of the public download, `.github/README.md` and
`PRIVACY.md` each carry a note beginning "This page describes the next version". Take both out in the commit that adds
the release notes. With `TOKENBAR_NOTARIZE=1` packaging stops while either is there. When `main` moves ahead again, put
them back with the same words and a link to the pages of the version just released.

```bash
(
  set -eu
  : "${TOKENBAR_VERSION:?set the version to release}"
  : "${TOKENBAR_IDENTITY:?set the local Developer ID fingerprint}"
  : "${TOKENBAR_NOTARY_PROFILE:?set the local notarytool profile name}"
  export TOKENBAR_IDENTITY TOKENBAR_NOTARY_PROFILE TOKENBAR_VERSION
  unset TOKENBAR_SKIP_BUILD TOKENBAR_INPUT_APP TOKENBAR_BUILD TOKENBAR_TIMESTAMP
  test -z "$(git status --porcelain --untracked-files=all)"
  test "$(git rev-parse HEAD)" = "$(gh api repos/meerkatmonster/best-dock-energy/git/ref/heads/main --jq .object.sha)"
  python3 -m unittest discover -s .github/scripts -p 'test_tokenbar*.py'
  bash Scripts/test_package_tokenbar.sh
  ARCHES="arm64 x86_64" TOKENBAR_NOTARIZE=1 TOKENBAR_DMG=1 Scripts/package_tokenbar.sh release
)
```

Stop on any failure. Test the resulting downloads on a clean Mac. From that same checkout, only when ready
to **publish publicly**, run this separate command (no dry run).

```bash
TOKENBAR_VERSION=<version> python3 .github/scripts/tokenbar-release.py local-publish
```

This checks the clean checkout against pushed main and requires the newest `tokenbar-ci.yml` push run for that exact
commit to be green; `TOKENBAR_PUBLISH_WITHOUT_CI=1` publishes without that check and says so. It verifies the universal
app in both downloads: commit, version, build, stapling, notices, and that the app, its three helpers and the disk image
are signed by team `QL335LQ4J8`, the first four with the Hardened Runtime and exactly the entitlements listed under "Team
ID and the Hardened Runtime". It stages only those downloads, notices, `SOURCE.json`, the reviewed notes and
`SHA256SUMS.txt`, and creates a draft `bde-v<version>` targeting the full commit SHA with the reviewed notes as its body.
It uploads one file at a time, small ones first and the checksums last, downloads every upload, verifies checksums and
byte equality, then checks main, draft target and tag availability again before publishing as latest. Avoid concurrent
writers.

**If it is interrupted, run the same command again.** Each transfer has a time limit and is tried again after 5, 15, 45
and 120 seconds. A later run goes on with its own draft: files already there with the right size and digest are kept, and
half uploads are deleted and sent again. The two downloads of the first attempt are kept in `dist/release-<version>/`, so
packaging again in between changes nothing. `main` may have moved on by then, if it still contains the release commit
and that commit is checked out. The command stops, and changes nothing, at a draft for another commit or with other
notes, title or files, at a tag without its release, and at a public release whose files differ. When the same files are
already public it prints the address and succeeds. Nothing is changed after publication, so it also works when the
repository uses immutable releases.

After publication verify the tag SHA and download from <https://github.com/meerkatmonster/best-dock-energy/releases/latest>
into an empty directory and run `shasum -a 256 -c SHA256SUMS.txt` there.

Upstream workflow hooks in `.github/workflows/release.yml` guard validation, availability and publication for
`steipete/CodexBar` only. The build jobs depend on successful validation. The same repository guard keeps
`upstream-monitor.yml` from opening fork issues. Never use upstream's `v*` namespace. Neither a Best Dock Energy tag nor
a release event dispatches any workflow here. There is no Homebrew or npm publication, and no appcast until "Signed
updates" is set up.

The separate `tokenbar-release.yml` is manual and restricted to fork main. It requires signing secrets
(`TOKENBAR_SIGNING_IDENTITY`, the certificate's name, is one of them, so that logs mask it) and an
ephemeral Xcode 27 runner and checks for successful `tokenbar-ci.yml` push CI on the exact commit before publishing. It
uses the same committed `docs/release-notes/<version>.md` as the release body (its preflight fails without it). Leave it
unconfigured for local releases.

### Continuous integration

`.github/workflows/tokenbar-ci.yml` runs on pushes to `main` and on pull requests, only in this repository, with
read-only permission and no secrets: the release script's tests, the packaging test, the locale and formatting checks,
the Dock tests, a build of the app, and the app tests of `Scripts/tokenbar_app_test.sh`: every `TokenBar*` suite, and
the upstream suites that guard the fork's own changes (sign-ins, consent, kept settings, no cached replies). Those are
listed in `Scripts/tokenbar_app_tests.txt`, which also names the ones that need a test program of their own. A
release-script test fails when the fork changes an upstream test file that has no line there, and after an upstream
merge until the list's `base` names the merged commit. A run in which no test matched fails too, because `swift test`
calls that a success. Tests that print nothing for ten minutes are stopped after a snapshot of what every thread was
doing. No more tests run at once than the Mac has cores, as several allow a helper program only seconds. A test must not
ask macOS for an app or file icon: on GitHub's Macs the icon service may never answer, and the main thread waits for it.
Two jobs run side by side. A newer push cancels the older run, so a commit that was overtaken may have no green run;
release the newest one. Upstream's `ci.yml` runs only in upstream's repository, so the full upstream suite does not run
on GitHub here: run it locally after an upstream merge.

It runs on an Intel Mac with Xcode 26.6, because GitHub's Apple silicon Macs are often not available; releases are built
and tested with Xcode 27 on Apple silicon. So a symbol that only the macOS 27 SDK declares needs
`#if compiler(>=6.4)` around its `if #available(macOS 27.0, *)`, which alone does not hide it from the older compiler.

### Signed updates

**Not in use.** Best Dock Energy has no update feed, and a normal package contains none: Sparkle never starts and the app
makes no request. The parts for a feed of our own are in place, and only packaging with both variables below turns them on.

What changes in such a build: on its second launch Sparkle asks whether to check for updates automatically, and until the
user agrees nothing is checked or installed (packaging leaves `SUEnableAutomaticChecks` out of Info.plist, and
`TokenBarUpdates` keeps the app from answering for the user). About shows the two switches, off, and **Check for
Updates…**, which works at once. No beta channel is shown or accepted. The feed itself must be signed, not only the
download. Checking tells GitHub the Mac's IP address, so before the first such release change the statements that say
there are no update checks: `PRIVACY.md`, the README's update paragraph and the release notes.

**Set up once, by the owner, on the signing Mac.** No script here creates, exports or prints the private key.

1. Build once, so that Sparkle's tools are in `.build/artifacts/sparkle/Sparkle/bin`.
2. `generate_keys --account best-dock-energy` creates the key in the login keychain and prints the public half.
   `generate_keys --account best-dock-energy -p` prints the public half again.
3. Back the key up: `generate_keys --account best-dock-energy -x <file>` writes the private key to a file. Put it on
   offline, encrypted storage, delete the copy on the Mac, and never commit it or give it to GitHub. **If the key is lost,
   installed copies can no longer update**; people must download a new version by hand. If it leaks, whoever has it can
   sign an update.

**For every release after that**, set these for both the packaging and the publishing command:

```bash
export TOKENBAR_FEED_URL=https://github.com/meerkatmonster/best-dock-energy/releases/latest/download/appcast.xml
export TOKENBAR_FEED_PUBLIC_KEY=<public half>
```

Packaging refuses one without the other, an address that is not https, and CodexBar's feed or key. Publishing checks that
the app contains exactly these values and that the keychain's key is the one built in, then signs the zip and an
`appcast.xml` for this version with Sparkle's `sign_update` (macOS may ask to allow it to use the key) and attaches the
feed to the release. `TOKENBAR_SPARKLE_ACCOUNT` names another keychain account and `TOKENBAR_SPARKLE_BIN` another folder
with the tools. Once a public version has the feed, a release published without the variables has no `appcast.xml`, and
installed copies then report a failed check. `tokenbar-release.yml` does not pass them: publish these releases locally.

Before relying on it, test one real update from a published version to the next on a spare Mac, once with Orca agents
paused: the app must resume them, or offer to, before it is replaced. That has not been tried.

### Version and build number

`TOKENBAR_VERSION` is the version people see (the default is `DEFAULT_VERSION` in the script).
`TOKENBAR_BUILD` defaults to the number of commits at `HEAD`, so a later release from `main` has a higher number
without anyone counting; set it yourself if there is no full git history. Release from `main`: another branch can
have more commits than a later `main` build. Settings → About shows both, as "Version <version> (<build>)". Raise
`DEFAULT_VERSION` in the commit that adds the next version's notes: `Scripts/test_package_tokenbar.sh` fails while it is
older than the newest file in `docs/release-notes`.

### What a friend does

Best Dock Energy needs macOS 14 or later.

1. Download it, then drag **Best Dock Energy** to **Applications** (unzip the zip first, or open the disk image).
2. Open it from Applications and confirm macOS's "downloaded from the Internet" question. It lives in the menu bar,
   with its panels beside the Dock, and has no Dock icon.
3. Allow **Accessibility** when asked (System Settings → Privacy & Security → Accessibility), so the panels can
   follow the Dock.
4. Allow **Calendar** access, for the Calendar widget: its menu has **Allow Calendar Access…**.
5. For Claude usage, have **Claude Code** installed and signed in on that Mac. Other providers need their own
   sign-in, as in CodexBar.

It does not update itself (see "Signed updates" for what is prepared): send a new build, and they quit Best Dock Energy and replace the app in Applications. Before
sending a build, it is worth downloading it in a browser on another Mac or a virtual machine and opening it once.

## Accessibility and re-signing

**Re-signing Best Dock Energy with a different identity resets its Accessibility and Calendar grants.** macOS ties each
grant to the signature that was running when you made it. A build signed with another identity (a self-signed
certificate replaced by an Apple Development one, another certificate, or any ad-hoc rebuild) no longer matches:
System Settings may still list Best Dock Energy as switched on, `AXIsProcessTrusted()` answers false, and `tccd` logs
"Failed to match existing code requirement for subject io.github.meerkatmonster.BestDockEnergy and service
kTCCServiceAccessibility". Without Accessibility the panels cannot read the Dock, so they park in the screen
corners at their narrowest.

**What Best Dock Energy does about Accessibility:**

- **A fresh install explains itself first.** At its first launch one small window says what the panels are and why
  Accessibility helps, with **Allow** and **Not Now** (`TokenBarWelcome.swift`; the rules are in `DockWelcome`). The
  system prompt appears only after Allow. Closing the window is Not Now, after which no launch asks again, not even
  under a new signature; the user's own **Allow Accessibility…** then shows the system prompt once, which also lists
  the app in System Settings. Quitting with the window open shows it again at the next launch. An install with an
  Accessibility record, a saved panel setting or the permission already granted never sees it and works as below.
  The answer is `tokenBarDockWelcomeAnswer` (`pending`, `allowed` or `notNow`).
- **It asks again, once per signature.** At launch it records a fingerprint of its own signature: the Team ID and
  the SHA-256 of the signing certificate (for an ad-hoc signature, the code directory hash), read with `SecCode`,
  with no Keychain access and no prompt. When it is not trusted and the fingerprint differs from the last build's,
  or none was recorded, it shows the system prompt. It never shows it twice for one signature, so declining, or
  switching Best Dock Energy off later, is respected. If the signature cannot be read, it asks only if it never has.
- **It says so while untrusted.** Both panels draw a small orange warning triangle in their top-right corner
  (`DockPanelContentView.accessibilityNoticeRect`, which a panel may move); clicking it, or the **Allow
  Accessibility…** custom action VoiceOver offers, does what the menu item below does. The usage panel keeps the
  triangle in that corner at every size: its titles, "+2", agents badge and pause control end short of it (in the
  one-icon grid, "S" and "W" move left). Both panels' tooltips and accessibility values start with "Best Dock Energy needs
  Accessibility permission to follow the Dock", both right-click menus start with **Allow Accessibility…**, and
  Settings → Dock shows a notice with the same button. The button opens System Settings → Privacy & Security →
  Accessibility; it does not show the system prompt.
- **It notices the grant.** It re-checks when macOS posts `com.apple.accessibility.api` (at once, then after 0.25
  and 1 second), and every 2 seconds while untrusted with a panel showing, in case that notification does not
  arrive. Once trusted it reads the Dock at once and the polling stops.
- **It logs each change once:** trust lost, granted, or missing after a signature change, naming the old and new
  signatures only by short prefixes of the team and certificate hash.
  `log show --last 1d --predicate 'subsystem == "io.github.meerkatmonster.BestDockEnergy" AND category == "accessibility"'`.

It keeps this in its own defaults: `tokenBarDockHasRequestedAccessibility`, `tokenBarDockAccessibilitySignature`,
`tokenBarDockAccessibilityWasTrusted`, `tokenBarDockAccessibilityAskedSignatures` and `tokenBarDockWelcomeAnswer`.

**Fixing it by hand**, if switching Best Dock Energy on in System Settings has no effect:

1. `tccutil reset Accessibility io.github.meerkatmonster.BestDockEnergy`, which removes the old grant.
2. In System Settings → Privacy & Security → Accessibility, switch Best Dock Energy on again; if it is not listed, add
   `/Applications/Best Dock Energy.app` with **+**. (Removing the entry with **−** and adding it again does the same
   without the command.) A running Best Dock Energy should follow within a few seconds; quit and reopen it if it does not.

`tccutil` alone does not make Best Dock Energy show the system prompt again: it has already asked for this signature.

**Calendars** has the same cause but none of this handling. If the Calendar widget stays without access after a
re-sign, run `tccutil reset Calendar io.github.meerkatmonster.BestDockEnergy`, then choose **Allow Calendar Access…** in the widget
menu.

## Temperature history

The temperature widget shows the hottest chip sensor now. Best Dock Energy also keeps, for each local day: the highest
reading and when it was first taken, and the time spent at 90°C or hotter and at 95°C or hotter (95°C is where the
gauge turns red). Fanless MacBook Airs slow down to protect themselves when hot.

**The switch.** The temperature is off on a fresh install; **Settings → Dock → Temperature → Show CPU temperature
(uses an undocumented macOS interface)** turns it on (see "Credential and sensor defaults").

**Where it shows.** All figures follow the system's °C or °F setting, and the strip changes as soon as the setting
does.

- A short tick on the temperature gauge's ring marks today's peak. It takes the text colour, not red: a past peak
  needs nothing from you. It is left off when the Dock is set so small that the strip is below 0.7 of its reference
  size (only possible with **Size → Match Dock Size**).
- The widget menu has **Peak today** and **Time at 95°C or hotter today** after the temperature, and a
  **Temperature History** submenu with the last seven days.
- The strip's hover text and accessibility value add "peak today 98°C at 2:05 PM".

**What is counted.** Only readings the widget monitor already takes, every two seconds; recording adds no sampling.
So nothing is recorded while the temperature widget is off or has no room, the strip is hidden (a full-screen Space),
the displays sleep, the screen is locked or the user session is switched away. A peak reached then is missed, and the
time spent hot is a lower bound. The widget menu's own readings count too while the strip shows the temperature.

**Rejected readings.** Anything that is not a number or lies outside 0–130°C is ignored. A single wild reading from
one die sensor would otherwise be the day's peak for good, so a reading more than 20°C above the one before it (and
the first reading after a launch or pause) waits for the next one, which must be no more than 20°C below it. A rise
that lasts is recorded one reading late with its own time; a spike gone within two seconds is dropped. The 20°C
figure is a judgement, not a measurement of this sensor's noise. Two wild readings in a row would pass.

**Days and clocks.** Days are local calendar days. Time between two readings counts at the earlier reading's
temperature, is split at midnight, and is measured on the monotonic clock, so changing the clock does not add or
remove time; a silence over 10 seconds on either clock counts as nothing. A peak dated later than now (the clock was
turned back) is shown without its time.

**Storage.** `~/Library/Application Support/Best Dock Energy/temperature-history.json` (folder 0700, file 0600), about 90
days, temperatures and times only. Changes are written at most once a minute while readings arrive, when they pause,
on quit and on SIGTERM; a crash can lose the last minute. Failures are logged by the `token-bar-temperature` logger.

**Settings → Dock → Temperature** has **Record temperature history** (on by default; turning it off keeps
what is stored and removes the tick and today's rows) and **Clear History…**, which asks first and, if it cannot
delete everything, keeps the whole history and says so.

The `dock_temp_*` strings are in all 23 locales; `DockTemperatureText.catalog` is their English source (except
the Settings pane's `dock_temp_show_*`) and `TokenBarTemperatureTextTests` keeps the tables equal to it. The non-English values are unreviewed machine
translations. The rest of the widget menu and the strip's hover text are translated too, from
`DockWidgetText.catalog`.

`swift run --disable-sandbox TokenBarDockDemo --temperature-sample` shows a made-up week, and
`--temperature-tour <folder>` saves screenshots of the strip, the widget menu and the history submenu. The demo never
reads or writes the history file. Tests: `Scripts/tokenbar_dock_test.sh --filter Temperature`.

## Orca agents and Pause All Agents

When Orca (`com.stablyai.orca`) is installed, the usage panel gains an AGENTS section: how many of Orca's Claude
Code and Codex agents are active now, today's peak, and which ones need you. **Settings → Dock → Orca Agents** has
these switches: **Show Orca agents** (on by default when Orca is installed; saved only once you change it, so
installing Orca later turns it on), **Include failed and stopped agents** (on by default), **Highlight the panel
when agents need you** (on by default; see "The attention highlight" below), **Notify me when an agent has waited 5
minutes** and **Stay awake only while agents work** (both off by default; see their sections below). The section, its hover previews,
VoiceOver text and both menus follow the app's language.

### What the section shows

**Counting.** Active means working (including waiting on a background job) or waiting for you (an approval or a
question), with orchestration workers counted as agents. Terminal agents count too. The daily peak is what Token
Bar saw while it was running; the Agents menu says so in its footer.

**Subagents.** An agent's running subagents are counted apart from the agents, never in the active count or its peak,
and never raise the highlight or a notification: the agent that started them is the one that asks. They come from the
same reading, from each agent row's `children[]`: those of kind `agent` that Orca lists as live and that work or wait,
the ones inside a workflow included. Commands, monitors and the workflow itself are not subagents. Only the kind, state
and liveness are decoded; names and descriptions can hold prompt text. A finished agent's children count only while
Orca can vouch for them (`subagentObservation` is `live`). Their daily peak has a file of its own,
`subagent-activity.json`, written like `agent-activity.json`.

- **A panel 7 icons wide on a bottom Dock** shows both: "agents 2 · peak 4" over "subagents 11 · peak 17". The second
  column takes the whole of the seventh icon, so the usage bars are as long as at 6. What needs attention takes the
  agents' peak's place, and Clear the row above it (or the header, from 34 pt icons); both counts stay. While paused,
  after a pause that went wrong, and while Orca is closed or unreadable, the section has its usual rows. A lone provider
  keeps its width: its section has "agents" over "subagents" without the peaks.
- **Beside the agent counts** (Settings → Dock → Usage panel, and the panel's right-click menu at 7 icons;
  `tokenBarDockAgentsExtra`) says what the second column shows. The default is today's peaks. The other choices take the
  agents' peak's place and leave "peak 17" below, except the last two, which take the whole column. What needs
  attention and Clear come before all of them, and the hover text says each in a sentence.
  - *Finished, not looked at* (`finished`): "done 3", the agents the Agents menu lists as not opened yet. The peak while
    there are none.
  - *Oldest running agent* (`oldest`): "oldest 48m", how long the working agent whose turn began first has been at it.
    Orca gives the start of a state, so an answered question starts the time again. The peak while none works.
  - *How long your limit lasts* (`limit`): "lasts 2h", until the first limit of any provider runs out at the present pace
    (the same forecast as the hover text); a tick when all last until they reset, a dash when that is not known. A limit
    that is used up already is not counted: its own row is red.
  - *Spent today* (`spentToday`): "today $42", what today's Claude and Codex use on this Mac would cost at API prices.
    An estimate, not a bill: a subscription costs what it costs. It needs **Track costs**, starts no scan of its own
    (Track costs reads the logs about every 15 minutes) and is a dash until there is a figure for today. "$42+" means
    that some of today's use has no known price or could not be read. The amount follows the currency setting.
  - *The last hour* (`lastHour`): twelve bars of five minutes, each the most agents and subagents at once, the present one
    white. Kept in memory only, so it starts empty after a launch; a gap means nothing was read.
  - *One dot per subagent* (`dots`): a large dot for each agent and a small one for each of its subagents. A hollow large
    dot is an agent that is done while its subagents still run. The peaks while nothing runs.
- **At any other size and on side Docks** the hover text and VoiceOver ("2 agents active, peak 4 today. 11 subagents,
  peak 17 today.") and the Agents menu have them. The menu also says how many each working agent runs.
- **The seventh icon is the first thing to go when the Dock is crowded** (`DockPanelConfiguration.widthWithoutExtras`):
  before the panel narrows further, moves to the Dock's other end or rises above it, wherever it was dragged, and also
  with "Keep its size and float above the Dock".

**The attention highlight.** While any agent waits for an approval or an answer, the whole usage panel turns
amber: the glass warms and a soft glow lights the inside of its edge. While the only agents needing attention are
failed or stopped ones you have not looked at (and Include failed and stopped agents is on), it turns a muted rose
instead; needs-you wins when both are present. It follows what the section shows (`DockAttentionLevel` in
`Sources/TokenBarDock/DockAttention.swift`), so a held-over reading while Orca is slow keeps it, and "not running" or
"changed format" clears it.

- **Motion.** One 0.9-second ease-in-out fade in, and the same fade out when nothing needs you. It never blinks,
  pulses or repeats; with Reduce Motion it changes at once. The fade runs in the render server and nothing runs while
  the panel is steady (measured with the demo: 0.00 s of CPU over 15 s without the highlight, 0.01 s over 30 s with
  it, which is the panel's existing 30-second redraw).
- **Legibility.** A neutral shade under the tint (black at 0.42, deeper than the resting panels' 0.35) keeps the
  white figures at 4.5:1 or better even over a light wallpaper, so the tinted panel is a little darker than usual. On the
  tint the attention words ("question", "approval", "failed") and their dots turn white and bold, so they do not vanish
  into the colour; the words carry the meaning, and amber and rose differ in lightness as well as hue.
- **Accessibility settings.** Increase Contrast swaps the glow for a solid 2 pt rim and lightens the tint; Reduce
  Transparency draws a flat fill and a solid rim, no glow. Both are followed live.
- **Increase Contrast without a highlight** reaches both panels' ordinary drawing too: grey text turns to the full
  label colour, dividers and dimmed readouts become stronger, and each panel gets a solid 1 pt edge. The empty part of
  every bar, ring and the battery turns dark with a thin light outline, and a dark provider colour is lightened, so that
  filled and empty differ by at least 3:1 on every panel colour. Clear and Resume get an outline. With
  the setting off nothing is drawn differently. Turning it on or off redraws the panels at once; no timer watches it.
- **VoiceOver** hears "Orca: 2 need you" (or "Orca: 1 needs attention") once each time the highlight rises, at
  medium priority; a growing list does not repeat it.
- Switching the setting off removes the highlight and the announcement; the section's rows are unchanged.
- Clearing the failed and stopped agents (next) ends the rose highlight.

**Small Dock icons.** Under 34 pt there is no room for header rows, so the section says everything in two rows. The
first keeps the active count ("active 38"); the second is today's peak, or, while something needs attention, what does:
"● Claude question" for one agent, "● need you 2" or "● failed 12" for more, counting only the agents that wait for you
when any do. The number beside the dot is never the active count, which has its word instead. While failed or stopped
agents show, Clear takes the first row with "40 active" beside it where both fit (in a longer language the count is left
to the hover text). A pause shows "paused 12m" and a pause that went wrong "Problem" and "7 active", above Resume. There
is no pause glyph at this size: the Agents menu and the right-click menu pause. The section stays narrow while a lone
provider, or a sentence such as "Install the Codex CLI to see usage", needs the width.

- **6 icons on a bottom Dock** have the full section, 1.5 icons wide. The usage bars are 15% shorter for it, and with
  two or more providers every reset countdown still fits, also beside "100%". A lone provider's large figure needs the
  width, so that panel keeps the narrow section.
- **3 to 5 icons, and side Docks**, keep the narrow section (0.85 icon), or their countdowns would go. The same rows
  drop the agent's name, and the word beside a number where it does not fit: "● 12".

**Clearing failed and stopped agents.** Best Dock Energy has no way to mark an agent as read in Orca, so it remembers
what you cleared itself (`OrcaClearedAgents`) and Orca goes on listing it. `TokenBarAgentsController.clear(_:)` marks
those agents as looked at in its copy of each reading, so the highlight, rows, "+N more", badge, hover and VoiceOver
text and the menu all leave them out together; active counts and the peak are untouched, and an agent waiting for you
is never cleared. There are three ways, each clearing exactly the agents it was showing, with no confirmation:

- **Clear** in the AGENTS section, while failed or stopped agents show and agents run. In a full section it sits in the
  header beside the pause glyph where the word fits there, and the header's active count gives way to it. Everywhere
  else it takes the section's first row: the active count moves to the second row, or stays in the header while an
  agent that needs you has the second row (then "+40" beside Clear counts the rest), and the peak is left to the hover
  text and menu. A narrow section keeps its attention dot. Under 34 pt icons see "Small Dock icons" below. The word is
  not scaled down with the panel: at 33 pt icons "Clear" is 8 pt. Where a language's word does not fit even at 5.5 pt
  (such as German at 33 pt and 5 icons), a cross stands in, with the words in its tooltip. It is there in every language at every panel width of 3 icons or more,
  from 21 pt icons on a bottom Dock and 27 pt on a side Dock; smaller Docks and badges (1 or 2 icons) have the menu.
  A mouse press clears what was drawn when the button went down, so an agent that fails in between is not cleared
  unseen, and releasing the mouse off the control cancels it. Its fills are Resume's, so the word stays readable over a
  light wallpaper; Increase Contrast adds an outline.
- **Clear All Failed (7)** in the Agents menu, under "Failed or Stopped" ("Clear All Failed and Stopped (7)" or "Clear
  All Stopped (2)" as they apply). Choosing it closes the menu, like any command.
- The same command as a VoiceOver action on the panel, at every size. Every way announces "Cleared 7 agents".

What is remembered is the agent, its state and when that state began, so the same agent failing again (a later time)
alerts again. An earlier time is the same run listed from another pane, and stays cleared; so does a terminal agent
without a session ID whose pane is parked, because its pane key is remembered too. Without a time from Orca an agent
stays cleared until it is seen in another state. Entries are forgotten only on a complete reading from the current
poll, never on a partial, held-over or failed one: at once when the agent is there and has moved on, and 7 to 8 days
after it was last seen when it is missing, because Orca can leave agents out for a moment while it restarts. The
last-seen time is brought up to date once a day, so polls do not write to defaults. Entries are saved as JSON in the
app's defaults under `tokenBarDockClearedOrcaAgents`: truncated SHA-256 hashes of Orca's agent ID and pane key, the
state and the two times, never a name, at most 1000, oldest dropped first. Damaged data counts as nothing
cleared. To see everything again, quit the app and run
`defaults delete io.github.meerkatmonster.BestDockEnergy tokenBarDockClearedOrcaAgents`.

`TOKENBAR_CLEAR_STILLS=<folder> Scripts/tokenbar_dock_test.sh --filter DockAgentsClearTests` saves stills of the
control at several sizes without opening a window (flat fills stand in for the glass and the glow).

`swift run --disable-sandbox TokenBarDockDemo --agents busy` shows it (`--agents ended` for rose, `--no-attention`
for off, `--a11y increase-contrast,reduce-transparency,reduce-motion` to preview those settings), and
`--attention-tour <folder>` saves screenshots of every severity, width and setting over a light and a dark backdrop.

**When Orca cannot be read.**

| Orca is… | The section | Hover preview and Agents menu |
| --- | --- | --- |
| Not running | "Orca closed" where the active count goes (a dash on narrow panels); today's peak stays; no pause control | "Orca is not running"; Pause All Agents… is disabled |
| Not answering | The last counts, dimmed, at every panel width, for two polls; then a dash, because the count is unknown | "Orca is not responding. As of 2 min ago: …", then "its last answer was …"; "Orca was slow to answer" instead while the last counts stand and the cause is a timeout |
| Read through the CLI fallback (at most once a minute) | The counts, drawn normally when just read; dimmed when held over between CLI reads | "Updated 1 min ago" when held over |
| Answering with only part of its list | The counts, dimmed; they are a lower bound | "Partial list: some workspaces could not be read", or "some agents could not be read" when the cause is agent rows |
| Answering in a shape Best Dock Energy does not know | Dashes, no pause control | "Orca changed how it reports agents"; Pause All Agents… is disabled |

Agents on paired or remote Orca hosts are not counted.

**What counts as partial.** Orca cutting its list short, or a workspace whose agent list cannot be read, makes a
reading partial ("some workspaces"). An agent row is known by its session ID, its terminal handle or, failing both,
its pane key (a terminal agent whose pane is parked has no live handle); rows that share any of these are one
agent. A row is left out and makes the reading partial ("some agents") only when it has none of them, or no state,
and it could be active: a finished row Best Dock Energy cannot identify cannot change the counts, so it is skipped
quietly.

**Slow answers.** Each socket call waits up to 5 s (`OrcaRuntimeClient.Configuration.defaultTimeout`). Orca's main
process can stall for 2 to 3 s under heavy load, and a 2 s deadline turned those stalls into "not responding";
polls run off the main thread and never overlap, so a slow answer only delays the next poll.

**Feed log.** Each change of the feed's state (status, complete or partial and why, held over, socket or CLI, and
the error) is logged once, not on every poll, under the `com.steipete.codexbar` subsystem, category
`token-bar-orca-feed`: as a warning when something is wrong, as info when it recovers. It never includes names,
IDs, the token or any text. To read it:

```bash
log show --last 6h --info --predicate 'subsystem == "com.steipete.codexbar" AND category == "token-bar-orca-feed"'
```

**Privacy.** Best Dock Energy decodes only states, times, agent kind, and workspace and project names and folders. It
never reads prompts, replies, tool input or previews, and it sends nothing anywhere. Orca can name a workspace (and
its folder) after the first message sent in it, so workspace names are never drawn on the panel: they appear only
in its hover previews, its VoiceOver text and the menus. Folders are used only to name agents in the pause menu and
print as `<folder>` in any log or description.

**The Agents menu** (click the AGENTS section) lists, in this order: the counts and peak (the peak alone while
paused, because Orca still counts paused agents as working, as in the hover text); agents that need you
(approvals first, then questions, longest-waiting first); failed or stopped agents you have not looked at in Orca or
cleared, led by Clear All Failed (see above);
a Working submenu grouped by workspace; a **Finished, Not Opened Yet** submenu of agents that finished and that you
have not looked at in Orca (newest first, without orchestration workers; it never changes the panel's highlight);
a **Using This Mac Most** submenu with each agent's CPU and memory, busiest first (measured when the menu opens, a
second or so, and filled in without rebuilding the open menu; not shown while paused); a **Busiest Moments** submenu with each of the last seven days' peak and when it was reached (left out until
something has been recorded);
then Pause All Agents… (or Resume All Agents), Open Orca and Agent
Settings…. It updates while open. Choosing an agent opens it:

| Agent | What Best Dock Energy runs | Lands on |
| --- | --- | --- |
| Terminal agent | `orca terminal switch --terminal <term_…> --json` | Its exact terminal pane |
| Chat agent | `orca worktree activate --environment local --worktree <selector> --json` | Its workspace (Orca has no external route to a chat tab yet; the row's tooltip says "Opens the workspace") |
| Folder workspace, or no valid selector | Nothing | Orca, brought forward |

The selector is `identity:wt2:local:<lowercase uuid>`, or `id:<repoId>::<absolute path>` for a git workspace Orca
lists without an identity (or with an identity that is not lowercase). The CLI is the launcher inside Orca.app
(`Contents/Resources/bin/orca`, found through LaunchServices), accepted only if it stays inside the bundle, is a
regular file owned by you or root, and is writable by nobody else; the feed's fallback uses the same check. It runs
off the main thread from `/`, with a fixed argument list, no shell, a 10-second limit and a fixed environment (`PATH`
set to the system folders, plus `HOME`, `USER`, `LOGNAME`, `TMPDIR` and `LANG`), so no `ORCA_*`, `NODE_OPTIONS` or
shell setting from wherever Best Dock Energy was started can redirect it. Orca is brought forward afterwards.

### Notifying about a long wait

With **Notify me when an agent has waited 5 minutes** on, Best Dock Energy posts one notification per agent and wait,
keyed by the agent and when the wait began (`Sources/TokenBarDock/OrcaWaitAlerts.swift`). Agents that become due
together share one. It names the kind of agent and what it wants, never the workspace, because Orca can derive that
name from a prompt and notifications show on the lock screen. When Orca does not say when a wait began, it counts from
the first reading that showed it. A terminal agent is followed by its pane as well as its ID, which changes when Orca
parks or reopens the pane; an agent in two panes waits since the earlier of the two times, also after that pane is closed. Held-over readings and paused agents are never announced, and a notification whose
agent was answered before delivery is dropped. Polling stops while the display sleeps or the screen is locked, so an
agent that crosses the limit then is announced once you are back; this does not reach you when you are away. Orca can
send notifications of its own, so the two may overlap.

A click on it opens that agent, as the Agents menu does. It brings Orca forward when the notification spoke of several
agents, and when the agent no longer waits or no current list has it. A click that starts the app comes before the first
list, so it waits for one, at most 15 seconds, and then brings Orca forward. A later click replaces it; quitting or
switching the section off drops it (`TokenBarAgentsController.openWaitingAgent`). The notification carries no address:
its identifier ends in a hash of the agent's ID, which is only compared with the agents in the present feed. It also
shows while one of Best Dock Energy's own windows is in front.

### Staying awake while agents work

**Stay awake only while agents work** holds one `PreventUserIdleSystemSleep` assertion ("Best Dock Energy: Orca agents
are working" in `pmset -g assertions`) while Orca reports an agent working or waiting on its own job. Working has no
time limit. Waiting on a job counts for at most four hours after any agent was last seen working
(`TokenBarAgentsAwake.monitoringLimit`), so a server an agent left running cannot keep the Mac awake for good;
if none has been seen working since launch, the four hours start at the first reading that shows the wait. It lets go
as soon as neither holds, when agents are paused, when Orca cannot be read, in Low Power Mode, on a battery below 20%
(or one that cannot be read), when switched off, and when the app quits. The display still sleeps, and closing the lid
still sleeps the Mac.

It differs from upstream's **Stay Awake** (Settings → Menu), which holds for as long as a local agent process exists,
even an idle one, and at any battery level. The two are independent; with both on, the Mac stays awake if either says so.

Orca's feed normally stops polling while the display sleeps or the screen is locked. While the assertion is held,
`TokenBarAgentsAwake` asks for a reading every 30 seconds, or it would never learn that the work had ended, and it lets
go after three minutes without any. With the option on, a Mac on battery uses more of it while agents work.

### Pause All Agents

Pausing freezes the process trees of Orca's verified agents (SIGSTOP), so they stop using CPU at once, and thaws them on
resume (SIGCONT). Agents in Orca's chats can be paused. Agents started directly in an Orca terminal tab cannot be at
present: the macOS `login` process above them runs as root, Best Dock Energy lists only processes that run as you, and
so it cannot confirm that the terminal is Orca's. Open Pause All Agents from the pause glyph in the AGENTS header, from
the Agents menu, from a panel's right-click menu (the usage panel's), or with VoiceOver's "Pause agents…" action.

**The pause menu is the confirmation.** It opens at once: it shows the last measured plan, or "Checking agents…" until
the first one arrives a second or so later, and fills itself in while open (measuring takes about 1.3 s, for
code-signature checks and a half-second CPU sample, and never runs on the main thread; Best Dock Energy also measures
ahead when the pointer reaches the AGENTS section or the Agents menu opens). It lists what it would freeze, busiest
first, with CPU and memory, says how many running agents it cannot pause (agents in a terminal, of another kind, on
another host, or whose signature does not check out), and warns when some agents look mid-reply. It says "At least"
before that number when an idle agent among those listed may hide a working one, and nothing when it knows of none. Then
it offers **Pause Until I Resume** (the default), then 15, 45 and 90 minutes. Nothing resumes on its own unless you
picked a time.

**While paused** the AGENTS section shows PAUSED with the elapsed time (or the time left, as "31m left") and a
Resume control that resumes at once. A deliberate pause is drawn without warning colours. After 45 minutes of an
untimed pause it turns orange and says "Still paused" where that fits (on small panels the badge turns solid
orange), and VoiceOver announces it once. A pause that went wrong is titled "Pause problem" in red ("Problem" where
that does not fit), keeps the active count and offers a red Resume, which is always safe; on one- and two-icon
panels the badge shows a red "!".

What pausing does and does not free:

- **CPU:** all of it, at once, including the agents' tool commands (builds, tests).
- **Memory:** nothing immediately. Frozen memory stays resident but becomes cheap for macOS to compress or swap
  out when another app needs it. Quitting agents is the only way to free it at once, and pausing never does that.
- **Work in progress** continues where it stopped, with known costs seen when real Claude agents were frozen:
  - A reply that was **streaming** can end with "API Error: The response stopped arriving" after a pause of a
    few minutes, and Orca then marks the agent failed; it needs another prompt. The pause menu warns when agents
    look mid-reply (their own process was using CPU during the plan's sample). This is a hint, not a guarantee.
  - Claude Code's **2-minute Bash tool timeout** fires straight after resuming a longer pause. The command moves
    to the background and its work survives, but the turn ends early. Test and network timeouts can fire too.
  - A `git` command frozen mid-operation keeps its lock file until resumed.
  - Orca keeps showing frozen agents as working and does not flag a hang.

**Agents are never left frozen silently.**

- **Quitting Best Dock Energy while paused** asks "Resume your Orca agents before quitting?": Resume and Quit, Keep Paused
  and Quit, or Cancel.
  - Resume and Quit resumes, then quits through the normal path. If some agents did not resume, or resuming takes
    more than 10 seconds, it asks again: Quit Anyway (the crash helper then resumes them about a minute later) or
    Don't Quit. After Don't Quit the panel shows what the engine reports, and the slow resume's result when it comes.
  - Keep Paused and Quit tells the crash helper to stand down, so the agents stay frozen until Best Dock Energy is opened
    again, which restores PAUSED at launch (a timed pause still ends at its time). If that cannot be recorded, it
    asks before quitting, because the helper would resume the agents. If the pause ended while the question was open,
    nothing is left to keep, and it quits.
  - A restart, shutdown or logout goes on by itself after either choice: Best Dock Energy holds that same quit open
    while it works, instead of cancelling it and quitting again. Only Cancel and Don't Quit stop it.
  - A second ⌘Q while either is being carried out waits for it. Quitting while agents are resuming waits for the
    resume, then asks only if something stayed frozen.
- **If Best Dock Energy crashes or is killed** while agents are paused, a small helper the pause started outside Best Dock Energy
  resumes every agent it froze, unless Best Dock Energy is running again within about a minute.
- **If that helper dies** while agents are paused, Best Dock Energy notices within 30 seconds and starts another. If it
  cannot, it says so once and offers Keep Paused or Resume All Agents, and keeps trying. Agents are never resumed
  just because the helper is gone.
- **If Orca quits** while agents are paused, Best Dock Energy resumes them: quitting Orca ends its agents, but a frozen
  process cannot act on that until it is resumed, so it would otherwise sit frozen in memory for nothing.
- **If the pause folder is deleted or damaged** while agents are paused, Best Dock Energy and the helper each still have
  the pause in memory. When the folder is gone, whichever notices first resumes the agents this pause froze (the helper
  looks four times a second); when the journal only cannot be read, they stay paused and Resume works from memory. That
  needs a folder the app can use for its lock: while the folder is replaced by a symbolic link, or belongs to someone
  else, Resume fails and the agents stay paused. Remove the link and Resume works again. Only
  after Keep Paused and Quit does nothing remember them, so resume before you delete anything. If the folder comes back
  later, the next pause clears its old record when none of those processes is stopped, and otherwise shows PAUSED with
  Resume, without resuming anything itself.
- **If something else resumes them** (the helper, or `--resume-now` below), the panel notices within 30 seconds. A known
  limit: if you stop one of those same processes yourself (`kill -STOP`) before it has noticed, the app takes that for a
  pause whose record was deleted, and resumes the process once.

**Resuming by hand.** Right-click either panel → Resume All Agents; it is there whenever a pause may still hold
agents, even with Orca quit or uninstalled, or the section switched off. If Best Dock Energy will not start, run:

```bash
"/Applications/Best Dock Energy.app/Contents/Helpers/TokenBarPauseHelper" --resume-now
```

It exits 0 when everything is resumed (or nothing was paused), 65 when the journal cannot be read, 75 when Token
Bar or another resume holds the lock or some processes could not be resumed yet (run it again), and 69 when the
journal folder is unsafe (wrong owner or a symlink). As a last resort, the journal at
`~/Library/Application Support/Best Dock Energy/paused.json` lists each frozen process; `kill -CONT <pid>` on each one
(children before parents) resumes it, after checking with `ps -o pid,stat,lstart -p <pid>` that its start time
matches the journal.

**Development builds** run from source have no bundled helper, and pausing refuses to start without one: the pause
menu says so and keeps its choices disabled. Package the app (`Scripts/package_tokenbar.sh`) to try pausing.

### How the pause engine works

The controller (`Sources/CodexBar/TokenBar/TokenBarAgentsController.swift`) owns one `AgentPauseEngine` for the
app's life. It listens to the engine's own state changes (a timed pause ending), asks the engine for its state at
launch and every 30 seconds while paused or failed, and drops a pause or resume result that arrives after a newer
request or after Best Dock Energy stopped. The engine names agents in the pause menu by matching each leader's working
directory to the longest workspace folder in the feed's latest reading (`OrcaWorkspaceDirectory`).

The engine (`AgentPauseEngine`, in `Sources/TokenBarDock/AgentPause*.swift`, `AgentProcessTable.swift`,
`AgentCodeSignature.swift` and `AgentTreeSelection.swift`) selects processes from an allowlist of verified facts,
never by name:

- **Chat agents:** a live record in `~/Library/Application Support/orca/provider-processes/*.json` whose start time
  matches the kernel's to the microsecond, running code that carries Claude Code's or Codex's signing identifier and
  its maker's Developer ID team (`AgentRuntime`), an Orca-signed parent, and the record's owner (the Orca app) above it.
- **Terminal agents** (the rule is in place, but none is found at present: `KernelProcessTable.processes` lists by
  effective user, which leaves out root's `login`): the same signature check, running in a system shell under
  `/usr/bin/login` under an Orca-signed process. The shell is paused too (stopped first, resumed last) only while the
  agent is its terminal's foreground job; otherwise only the agent's own subtree is paused.
- **Where the agent is installed does not matter.** Orca starts your own copy when there is one (`~/.local/bin/claude`,
  Homebrew) and otherwise its managed one, and the maker signs both alike. A path, a name or a signature alone never
  selects a process. Signatures are the slow part, so they are checked last, and only for processes that a record or an
  Orca-style terminal points at.
- Each agent's descendants are included. Never included: pid 1, Best Dock Energy and its ancestors (a tree containing
  them is skipped whole), other users' processes, processes already stopped by job control, and anything inside
  Orca's app bundle (helpers, renderers, the daemon, the provider watcher) with everything below it.

**One transaction at a time.** Pausing, resuming, launch restore, Keep Paused, the helper's resume and
`--resume-now` all take one cross-process lock and re-read the journal's generation before signalling or clearing.

**Pausing**, under that lock:

1. Writes `~/Library/Application Support/Best Dock Energy/paused.json` (version 2; folder 0700, files 0600, opened without
   following links) and the owner record, for a new generation.
2. Starts `Contents/Helpers/TokenBarPauseHelper` in its own session with a minimal environment, and waits up to 5
   seconds for it to acknowledge this generation and owner. No acknowledged helper, no pause: the journal is
   cleared and nothing is stopped.
3. Journals each batch as pending, stops it top-down (re-checking each process's identity, parent, image and, for
   leaders, code signature right before the signal), then marks only the stops that took as stopped. It
   re-enumerates until no new process appears.

Resume chosen while step 2 still waits cancels the pause: nothing is stopped.

**Resuming** walks the journal deepest first, so a shared shell resumes after its children, and sends SIGCONT only
to processes it stopped (or, after a crash mid-batch, pending ones that are stopped now). A process whose lookup
fails is kept for a retry rather than forgotten. From a copy in memory (`PauseRecovery.resumeMissing`) the rule is
stricter: only processes marked stopped, with the same pid, start time, user and boot, that are stopped now, and only
when no journal or owner record of another pause is on disk. The engine keeps a copy only of a pause its own app owns.

**Process IDs.** macOS has no signal bound to a process identity, so each signal re-reads the pid's start time, user
and parent just before and just after `kill`, and undoes a stop that reached a reissued pid. Parents stop before
children and resume after them. The remaining window is the first process of each tree being killed by someone
else, reaped and its pid reissued within microseconds.

**Time.** Timed pauses and the helper's one-minute grace run on the boot clock, which counts sleep and ignores
wall-clock changes; deadlines are checked every 15 seconds, on wake and at launch. A resume that could not finish
keeps the deadline, and one that is already past is tried again every 15 seconds.
Only the engine ends a timed pause. The end the panel shows is a wall-clock time, worked out again after the Mac's
clock was changed.

**Whom the helper trusts.** It keeps trusting the Best Dock Energy process it was started for by pid and start time, so
moving or renaming the app while agents are paused does not look like a crash. A new process that takes the pause
over must run the same executable or meet the first one's designated code-signing requirement (`PauseOwnerTrust`).
An ad-hoc signed build has no lasting identity: a *different* ad-hoc build started from another path is not accepted.

The helper's `--journal-dir` option is for tests only (it needs `TOKENBAR_PAUSE_TEST_DIRECTORY=1`).

Tests: `Scripts/tokenbar_dock_test.sh --filter AgentPause` (synthetic process tables, plus one test that freezes
and resumes a throwaway `sleep` tree of its own), and `swift test --filter TokenBarAgentsController` for the
app-side flows with a fake feed and engine. Two opt-in tests: `TOKENBAR_PAUSE_HELPER=<built helper>` runs the crash
helper end to end (about a minute), and `TOKENBAR_LIVE_PAUSE_PLAN=1` runs the real allowlist read-only against this
Mac's Orca and prints counts; neither signals any process it did not start.

## Verify on a running app

```bash
Scripts/tokenbar_verify.sh wait-visible 300            # add usage or widgets to wait for one panel only
Scripts/tokenbar_verify.sh capture /tmp/dock.png
Scripts/tokenbar_verify.sh click usage /tmp/usage-menu.png --timeout 6
Scripts/tokenbar_verify.sh context-menu usage "Dock Settings"
```

The terminal that runs the tool needs Accessibility access for `click`, `context-menu` and `dock`, and Screen
Recording access for `capture` and for `click`'s screenshot. The tool finds the app by bundle identifier,
`io.github.meerkatmonster.BestDockEnergy` unless `TOKENBAR_BUNDLE_ID` names another. Never use `context-menu usage "Refresh"`:
Refresh Now is the action that may raise the Claude Keychain prompt.

The panels are borderless, non-activating windows. Accessibility lists each as a window ("Best Dock Energy Usage",
"Best Dock Energy Widgets") holding one labelled button whose value is the panel's readout. The button answers the press
and show-menu actions like a click and a right-click, for VoiceOver and other assistive technologies, and offers the
agents actions by name. The tool does not use them: it checks what a pointer does, and the panels ignore events posted
directly to the process, so it sends real clicks; the pointer jumps briefly and returns. The panels hide with the Dock in full-screen Spaces and on a locked screen.
`wait-visible` prints, for each panel, whether the window server lists it, whether its center is on a display,
and whether it is uncovered there (and what covers it), and exits with code 2 if a panel never passes all three.
It waits for both panels unless given `usage` or `widgets`, so with the widget strip switched off, pass `usage`.

`click` and `context-menu` check the exact window ID, owner, and topmost window at the panel's center
immediately before posting the click. If the original panel moved away from that point, is covered, or is
off-display, the tool exits with code 4.

Both commands wait up to 6 seconds for a new Best Dock Energy menu window and print `timeToOpenMs`, measured from mouse-up
to the first observation. Observation starts at mouse-up and polls every 10 ms at first; the pointer goes back
60 ms after the click. `--timeout seconds` overrides the wait. A timeout exits with code 3. `click` sends Escape
only while the newly opened menu is still verified as the current menu, and succeeds only if that menu closes and
no newly opened Best Dock Energy menu takes its place within 0.4 seconds (the app can rebuild and reopen an open usage
menu). `context-menu` invokes a unique, enabled,
case-insensitive title-prefix match through Accessibility. If the menu or item cannot be verified, the tool exits
with code 7.

`capture <out.png> [usage|widgets]` uses the usage panel's display by default and frames the Dock and panels on that
display. Menu screenshots are also clamped to the clicked panel's display. Screenshot failures exit with code 5.

Exit codes: 0 success, 1 app not running, 2 panel hidden, 3 menu timeout, 4 unsafe click target, 5 screenshot
failure, 6 permission unavailable or a system prompt visible, 7 menu or item unverified, 64 invalid arguments.

### Tracing panel clicks

To find out why a click on a panel opened no menu, turn on the click trace:

```bash
defaults write io.github.meerkatmonster.BestDockEnergy tokenBarDockClickTracing -bool true    # off: -bool false, or delete the key
```

The setting is checked on every click, so no relaunch is needed. Each step of the click path is appended to
`~/Library/Logs/Best Dock Energy/dock-click-trace.log` with a local timestamp and its UTC offset (as in
`2026-11-29T10:44:26.928-05:00`, matching `log show`) and the milliseconds since the previous step:
mouse down and up (with how long each event waited), the click callback, the menu lookup (whether a menu came back
and how many menus CodexBar believed were open), `menu.update()`, the measured menu size, and the `popUp` call and
its result. The file keeps its last 300 lines and holds no usage figures, account names, or calendar text. The setting
lives in the app's own defaults domain, so a build with another bundle identifier needs that identifier instead.

## Cost refreshes

`TokenBarDockCoordinator.start` installs `CostUsageRefreshPolicy.app`. The CLI and upstream's own tests install nothing
and keep upstream's behaviour. Reports are the same either way.

- **Claude report memos** (`claude-v6.report-memo.json` and `claude-history-v6.report-memo.json`, about 15 MB each) are
  written at most every 30 minutes, and once on a normal quit. In between, the report is held in memory and a file of a
  few kilobytes, `<memo>.certificate`, records which transcript cache the held report belongs to. After a crash, or
  `pkill`, which is not a normal quit, the old memo is rejected and the certificate lets the next launch rebuild the
  report from the cached rows. Without it upstream's window check would parse every transcript again. Official CodexBar,
  which shares the folder, ignores the file.
- **One decoded Codex history and one Claude folder listing** serve all reports of a refresh, and are dropped 20 seconds
  after their last use. The history is reused only while the database stamp is unchanged. The listing is reused only
  while every folder in it is unchanged, and each transcript's size and time is still read each time.
- **The device number** in a stored file identity (`device:inode`) is ignored when comparing, because macOS can give the
  same volume another one after a restart. It is still written, so old caches and official CodexBar keep working.
- **Equal price catalogs** in several cost caches share one decoded copy.

## Things that will surprise you

- **Shared state with CodexBar.** Best Dock Energy reads the same provider config (`~/.config/codexbar/config.json`) and
  history folder. Running both apps doubles the polling.
- **Claude sign-in.** The OAuth source, off unless you choose it, reads Claude Code's Keychain item. macOS asks the
  user to approve that read, and only a manual refresh (right-click a panel → Refresh Now) raises the prompt.
- **Temperature** comes from private IOKit sensor calls, looked up at runtime. If a future macOS removes them,
  only that reading disappears.
- **Network download** can read low: on some Macs the Wi-Fi interface reports no received bytes, so the widget
  falls back to the tunnel interface's counters. When neither counts while upload traffic moves, the widget shows
  "–" and the menu says "unavailable" rather than 0 KB/s.
- **Widget sampling** reads only the sensors the widgets on screen need, and stops while the displays sleep, the
  screen is locked, the user session is switched away, or the strip is hidden (full-screen Spaces). A strip of
  clocks and the calendar reads no sensor. The widget menu takes a full reading and runs `ps` in the background
  when it opens. Notifications report changes only, so the lock, session and display states are also read at launch,
  and the lock and session again after every wake. An unlock, a return to the session or a wake that macOS never reported
  is found when a panel is shown, comes into view or is clicked, or the Space changes: all of it is read again then, only
  to clear it, and a sleep reported less than five seconds ago is left alone because the display can still read awake.
  Those seconds do not count time asleep, so they can still be running after a night; the state is then read once more
  when they end (`SystemActivityMonitor.noteUserPresence`). The Orca feed, which keeps its own lock, session and display state, is
  told of the same signs and follows the same rule (`OrcaAgentMonitor.noteUserPresence`).
  The battery's temperature sensors are read for the menu only. A new reading redraws the strip only when a figure, a
  colour or the network trend changes, and the hover and VoiceOver texts are built when asked for
  (`DockWidgetsContentView`).
- **Free disk space** on the strip counts what macOS could reclaim, which the system works out at a cost of some 20 ms
  of CPU and 180 log lines a time. Every 30 seconds the strip therefore only compares the free blocks, and takes the full
  figure again when they have moved by 0.5 GB, or after 10 minutes. A change in reclaimable space alone can show that
  late. A warning colour never appears late: while the free blocks alone would give another colour than the one shown,
  or are within 1% of the disk of doing so, the full figure is read every 30 seconds. It can stay for up to 10 minutes
  once there is space again, when only the reclaimable space grew. Opening the widget menu reads it afresh.
- **Reading the Dock** stops in those same states except full-screen Spaces, where a missed change could show the
  panels misplaced for a moment on return (`DockGeometryMonitor.isSuspended`). Waking the display, unlocking the
  screen or switching back to the session reads it at once, and the time in between does not count towards the 10
  seconds a failed read may keep the last frame. A read still running when it stops is dropped.
- **The strip's clocks** redraw as each minute turns. Timers do not count time asleep, so the timer is set again
  after a wake.
- **Calendar access** is never requested at launch, although the Calendar widget is on by default. The system
  prompt appears when the user turns the widget on, or chooses "Allow Calendar Access…" in the widget menu. Calendar
  data is read only while the widget is on screen. It is read again when the calendars, the time zone, the clock or
  the day change, and every 15 minutes in case such a notice was missed. In between, each minute only checks the access
  and drops events that have ended, because reading holds up the main thread for some 50 ms.
- **Capacity history** is stored at `~/Library/Application Support/Best Dock Energy/capacity-history.json` (folder 0700,
  file 0600, tightened at launch). The first reading after launch is saved within seconds, then every ten
  readings, on quit, and on SIGTERM; `SIGKILL` or a crash can lose up to ten minutes. Memory is read every minute; free
  disk space, a slow and costly reading, every ten. Failed saves are retried and
  logged by the `token-bar-capacity` logger with the failing step and errno. If Clear History cannot delete
  everything, it keeps the whole history, says so in Settings, and logs the errno. Swap traffic is recorded per
  hour since this change; older history has only allocated swap, which counts toward advice only under pressure.
- **Agent and subagent peaks** that cannot be saved are logged by the `token-bar-agent-activity` logger, once per failure in a row,
  and the save is tried again on the next reading.
- **A history file that cannot be read whole is kept once.** If the capacity, temperature or agent-peak file is
  corrupt, unreadable, written by a newer version (`version` above 1), or holds records that had to be dropped (such as
  days still ahead because the clock was turned back), the app loads what it can. Before the first save replaces the
  file, it is kept beside it as `<name>.unreadable.json` (0600), replacing any earlier one. Without that copy the save
  fails and is retried. Nothing reads the copy again: to recover it, quit the app and rename it. **Clear History…**
  deletes it with the history. Expired records do not count as lost.
- **Orca ends what its agents launch.** `open` passes the caller's environment to the app it opens, and so does
  LaunchServices. A Best Dock Energy opened from an Orca agent's shell therefore carries the session's `ORCA_PROVIDER_TREE`
  marker. When Orca evicts the idle session, about 30 minutes after its last turn, it sends SIGTERM to every process
  carrying the marker. Best Dock Energy guards against this at launch (`TokenBarCleanLaunch`):
  - If it finds any agent-session variable (`ORCA_*`, `CLAUDECODE`, `CLAUDE_CODE_*`, `CLAUDE_PID`,
    `CLAUDE_AGENT_SDK_VERSION`, `AI_AGENT`), it starts a clean copy through LaunchServices before any AppKit setup,
    then exits.
  - The clean copy gets only `HOME`, `USER`, `LOGNAME` and a system `PATH` (plus `TOKENBAR_FEATURES` if set), the
    same as the `env -i` launch above; launchd adds the rest as for a Dock launch. LaunchServices forwards the
    caller's current environment and `OpenConfiguration.environment` only adds to it, so the copy empties its own
    environment before the call.
  - The clean copy is passed `--tokenbar-clean-relaunch` and the first copy's process ID
    (`--tokenbar-relaunched-from=`), and never relaunches again. If another copy already runs, the clean one exits and
    leaves it alone: no copy ever quits another, which could be holding paused agents. If it still finds a marker, or
    the relaunch fails, Best Dock Energy keeps running and logs why.
  - The copy that exits has not started its panels or touched the pause journal. If agents are paused, the clean
    copy takes the journal over at launch, within the crash helper's 60-second window.

  A child process that exits at the very moment of the signal makes macOS hand over the child's pid instead of the
  sender's; the log then says the sender is unknown rather than naming the child.
  Every unexpected SIGTERM is logged with its sender's pid, name and path (`TerminationSignalSender`), because Token
  Bar re-sends SIGTERM to itself after saving and launchd then names Best Dock Energy as the sender. Both kinds of line are
  logged at error level, so the unified log keeps them:
  `log show --last 1d --predicate 'subsystem == "io.github.meerkatmonster.BestDockEnergy" AND category IN {"launch", "termination"}'`.
  To check how a running Best Dock Energy was launched, find the app's pid (a Dock reader helper runs the same
  executable, so leave it out):
  `pgrep -f 'Best Dock Energy.app/Contents/MacOS/CodexBar' | paste -sd, - | xargs ps -o pid=,command= -p | grep -v -- --tokenbar-dock-reader`.
  Then `ps -E -o command= -p <pid> | tr ' ' '\n' | grep -c '^ORCA_PROVIDER_TREE='` prints 0 for a clean launch.
- **The Dock can refuse a trusted Best Dock Energy until it is replaced.** The Dock checks each Accessibility client
  with tccd once, on its first request, and keeps the answer for that client's lifetime. At login on 2026-12-01
  tccd ran out of file descriptors for four seconds (`Too many open files` in its log), refused the Dock's check of
  Best Dock Energy, and every later read was refused although Best Dock Energy was trusted: the panels sat in the screen corners
  at their narrowest until Best Dock Energy was relaunched.
  - **The helper.** When the Dock refuses Best Dock Energy (`kAXErrorAPIDisabled`) while Best Dock Energy is trusted, Best Dock Energy
    reads the Dock through a helper: a child copy of its own executable started with `--tokenbar-dock-reader`,
    which tccd attributes to Best Dock Energy. Only a refusal starts one. While Best Dock Energy is not trusted, or the Dock is
    starting or busy (no bar yet, `kAXErrorCannotComplete`), reads stay in Best Dock Energy on the normal 2-second poll,
    so a fresh Accessibility grant or a slow login is followed within one poll (see also "Accessibility and
    re-signing").
  - **An unconfirmed assumption.** That the Dock checks the helper afresh assumes it keys its answer by client
    process, not by responsible app. The incident does not settle it: the relaunched Best Dock Energy was both. To
    confirm it, a signed tool that is not in the Accessibility list reads the Dock (so the Dock refuses it), is
    then added to the list, and starts a child with `Process` that reads the Dock: the child succeeding while the
    parent is still refused confirms it.
  - **Bounds.** A helper that is refused, untrusted or silent is replaced after 2, 4, 8 … seconds, doubling up to
    15 minutes. A helper that answers is kept through passing errors (a busy Dock). After 5 refused helpers in a
    row the log says, at error level, that Best Dock Energy must be quit and reopened; after 12 (about 45 minutes) no
    more start until the Dock restarts or the panels are shown again. Throughout, Best Dock Energy tries reading the
    Dock itself every minute and stops the helper once that works, and a restarted Dock is read in Best Dock Energy first.
  - **The process.** The helper idles on a pipe, reads only the Dock (whatever pid it is asked about), exits
    with Best Dock Energy, and runs only while the panels are shown. It is started from the executable on disk, so after
    an in-place reinstall a running Best Dock Energy starts the new binary as its helper; a changed protocol reads as no
    answer and is backed off. Only a Best Dock Energy build (`TokenBarFeatures`) answers `--tokenbar-dock-reader`.
  - **Panels something else moved.** After each read of a Dock that has not changed, a panel more than half a point
    from where it was last laid out is put back at once (`DockPanelController.restorePlace`), so macOS rearranging
    windows for a display cannot leave one over the Dock. Never during a drag or the panel's own animation, and only
    once for a spot macOS will not let it leave. A drag whose mouse-up never came ends where the panel is, when reading
    the Dock is suspended or at the next press, so it cannot block layout. New targets are compared with the last one
    requested, not with the window's frame, which is in between during an animation.
  - **The Dock's process.** macOS's list of running apps sometimes leaves the Dock out for a moment. The process found
    last is then kept, as long as it still runs the Dock's own executable (`DockProcessLookup`).
  - **Odd frames.** Frames no Dock can have (thinner than 8pt, thicker than 600pt, or longer than the screens)
    count as no reading.
  - **Checking it.** Every decision is logged once per change:
    `log show --last 1d --info --predicate 'subsystem == "io.github.meerkatmonster.BestDockEnergy" AND category == "dock-geometry"'`.
    `ps -o pid,command -p $(pgrep -f -- --tokenbar-dock-reader)` shows a running helper. To check the helper path
    on a running app, make Best Dock Energy treat itself as refused (checked on every read, so no relaunch is needed):
    `defaults write io.github.meerkatmonster.BestDockEnergy tokenBarDockReadThroughHelper -bool true`. After `defaults delete
    io.github.meerkatmonster.BestDockEnergy tokenBarDockReadThroughHelper`, Best Dock Energy reads the Dock itself again and stops the
    helper within a minute. The demo takes `-tokenBarDockReadThroughHelper YES` on its command line.
- **The process is named `CodexBar`.** Upstream's `pkill -x CodexBar` (AGENTS.md, `Scripts/compile_and_run.sh`)
  also ends a running Best Dock Energy. To stop only Best Dock Energy, match its path:
  `pkill -f "Best Dock Energy.app/Contents/MacOS/CodexBar"`. Never give `pkill -f` a short pattern: `-f` matches the whole
  command line, so `cat` matches everything under `/Applications`.
