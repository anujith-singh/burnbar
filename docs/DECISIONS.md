# Burnbar: decision log

Why Burnbar is built the way it is: what was tried, what was measured, and what was decided.
Built and tuned in November 2026 on macOS 27.2 (Apple Silicon, three displays: one built-in and two
external), Swift 6.4, Command Line Tools only (no Xcode).

Read this before changing the menu bar item's look, the colours, the refresh policy or the data
source. Several "obvious" fixes were tried and failed for reasons that only show on a real menu bar;
they are recorded here so they aren't tried again.

---

## 1. Data source

| Decision | Why / evidence |
|---|---|
| `GET https://api.anthropic.com/api/oauth/usage`, headers `Authorization: Bearer <token>`, `anthropic-beta: oauth-2025-04-20` | Verified with a live call (HTTP 200) in November 2026. A trimmed sample with the same structure is the test fixture `Tests/BurnbarCoreTests/Fixtures/usage-sample.json`. |
| Parse both `five_hour` / `seven_day` objects **and** the `limits[]` array | In the live response `seven_day_opus` / `seven_day_sonnet` were null and the per-model weekly limit appeared only in `limits[]` as `kind: "weekly_scoped"`. The API is undocumented, so it is parsed defensively (numbers or numeric strings, booleans rejected, values clamped). |
| Show "Weekly limit used by" (Claude Code / Cowork / Chats) | Present in the live response as `seven_day_breakdown.rows[].percent_of_limit`. |
| Round every `resets_at` to the minute | Two calls 20 s apart returned `17:39:59.548` and `17:40:00.225` for the same window. Rounding keeps countdowns stable and lets stored samples be matched to a window (±2 min tolerance). |
| Token from Keychain item `Claude Code-credentials` → `claudeAiOauth.accessToken`, `expiresAt` (ms), `refreshTokenExpiresAt` (ms) | The structure Claude Code stores. The access token lives about 8 h. On 2026-11-20 a fresh login showed a refresh-token expiry about 27 days out. Whether a renewal extends it is not yet known: the `renewal ok` log line records both expiries so it can be checked. |
| **Burnbar never refreshes or writes the token** | A refresh rotates the refresh token and would sign Claude Code out. Anthropic's terms also say developers "may not collect, store, or intermediate" Claude.ai credentials, so Burnbar doesn't run its own OAuth refresh or login either (rejected: refreshing with Claude Code's client ID and writing back, as Usage-Bar PR #41 does; a `claude setup-token` token, which has inference scope only, without `user:profile`, so `/api/oauth/usage` answers 403). |
| **An expired token is renewed by running `claude mcp get burnbar-renewal-probe`** | Only the CLI renews this Keychain item, and only when it runs. The Claude desktop app's Code tab signs in separately, so someone who uses Claude Code only there saw "token has expired" every ~8 h (2026-11-20). Running the official `claude` binary lets Claude Code renew its own token under its own lock. `mcp get` with an unconfigured name loads the sign-in, starts no MCP server, opens no browser, makes no model call and exits 1 ("No MCP server named …"); measured 1.6 s on Claude Code 2.1.303. `claude auth status` was used to renew before, but hemsoft-dev/codexbar#170 reports it stopped renewing at 2.1.300 (expiry unchanged, while `mcp list` renewed); `mcp list` itself starts and health-checks every MCP server. |
| Renew only once the access token has expired; judge success by the Keychain | Claude Code decides when its token needs refreshing, so asking earlier could be a no-op that looks like a failure. Success means `expiresAt` is now in the future and later than before, never the exit status or output, so a Claude Code version that stops renewing on this command fails visibly. |
| Background renewals ≥ 15 min apart; Refresh Now always tries; none once `refreshTokenExpiresAt` has passed | A renewal that keeps failing costs one short process per 15 min. A user who clicks Refresh Now is waiting. An expired refresh token can only be fixed by `claude auth login`, which the panel says. |
| Find `claude` in `~/.local/bin`, `/opt/homebrew/bin`, `/usr/local/bin`, then the login shell's `command -v claude`; run it from `~` with `CLAUDE*`/`ANTHROPIC*` variables removed | Apps launched from Finder or at login don't inherit the shell's PATH. A `CLAUDE_CONFIG_DIR` could point the CLI at a different Keychain item from the one Burnbar reads. 120 s timeout, because killing `claude` after the server rotates the refresh token but before it is saved would sign Claude Code out; output is discarded, never logged. |
| Read the Keychain with `/usr/bin/security find-generic-password -w`, not `SecItemCopyMatching` | Claude Code created the item with `security`, so that binary is on the item's access list: no permission prompt, and no re-prompt after every rebuild (ad-hoc signatures change each build). A 10 s watchdog stops a stuck prompt from hanging a fetch. |
| 401/403 → signed-out state; Keychain errors → also signed-out (normal interval) | An invalid token was confirmed to return 401. Keychain errors (denied prompt, locked keychain) aren't transient, so they must not take the fast-retry path (found in code review). |
| 429 → back off `max(Retry-After, 60 s × 2ⁿ)`, capped at 30 min; Retry-After clamped to 1 h | Code review found that a small Retry-After after a network failure could otherwise retry every 30 s indefinitely. |

## 2. Refresh policy

- On power 5 min (3 min if session ≥ 80 %; 2 min until 29 Nov 2026, which alone is the endpoint's ~30 an hour, §13); on battery 15 min (5 min if ≥ 80 %). Weekly usage never
  affects the interval. The usage timeline (§12) can add readings in between; each one also updates
  the bar.
- Paused while asleep, screen-locked (unless the timeline is on, §12), or the user session is
  switched out; fetch ~3 s after
  wake/unlock. A pending wake fetch isn't pushed back by a power-source change (code review).
- Fetch once ~10 s after a reset time passes. Timers carry 10 % tolerance (≤ 60 s). Countdowns
  redraw on minute boundaries with no network.
- Failed fetch: keep values, grey them out, show the real age. Transient failures retry at 30 s,
  1, 2, 4 min (capped at the interval).
- **Verified on real hardware** (from persisted logs): unplugging moved the interval from 300 to
  900 s and the next fetch to last + 15 min; replugging restored 300 s; lock/unlock and sleep/wake
  paused and resumed with one fetch 3–4 s later; idle display sleep paused.
- **Not verified live:** the post-reset fetch, the 3-minute interval at ≥ 80 %, and
  greying after a real failed fetch.
- Logging is at `.notice` level: `.info` messages are kept in memory only and were lost before they
  could be read.

## 3. Colour logic

- **Session (S):** green < 50 %, amber 50–80 %, red ≥ 80 %.
- **Week (W):** by *pace*, usage projected to the reset at the **average rate since the week
  began**: green < 80 %, amber 80–100 %, red ≥ 100 % or ≥ 95 % used. The since-reset average is used
  because a week includes nights and weekends. For the first 12 h after a reset, the session
  thresholds apply to the raw %.
- **"At this rate you'll hit the limit ~Fri 9 PM":** shown only if the forecast lands before the
  reset. The rate comes from stored samples (last 1 h for session, 6 h for week), falling back to
  the since-reset average until enough samples exist. Every reading is appended to
  `~/Library/Application Support/Burnbar/usage-log.csv` (kept 30 days); the last 48 h are held in
  memory. Older versions kept 48 h in `samples.json`, which is imported once on upgrade.
- The 80 / 100 % pace thresholds are an initial choice and haven't been tuned against real use.

## 4. Countdown format

Notion style: `2 h 2 m`, `1 d 13 h`, `42 m`. A narrow no-break space (U+202F) joins each number to
its unit, a normal space separates components, no zero-padding. Under a day, minutes appear; from a
day up, hours are the smallest unit. The same format is used in the menu bar and the dropdown.

## 5. How macOS 27 draws a menu bar item (measured; drives §6–7)

These were established by experiment and are why the drawing code looks the way it does.

1. **The item is drawn once per display.** A per-pass log showed separate drawing passes per screen.
2. **Every pass uses a *dark* appearance, even in Light mode.** Logged passes were `DarkAqua` and
   `VibrantDark` (with occasional `Aqua` / `VibrantLight`), never reliably matching the bar's real
   look. So a view's `effectiveAppearance` can't tell light from dark. **The theme comes from
   `NSApp.effectiveAppearance` (the system Light/Dark setting).** An earlier version used the view's
   appearance and drew dark-mode colours in Light mode.
3. **Colour-per-pass test:** each appearance was painted a different colour and all three screens
   were photographed. The **active screen** always showed the **VibrantDark** pass; **other
   screens** always showed the **DarkAqua** pass; the Aqua pass was never visible. So
   `NSAppearance.currentDrawing()` being vibrant means "drawing for the active screen", which is how
   per-screen colours work. This is undocumented behaviour and could change in a future macOS.
4. **The active screen washes out coloured content on light menu bars.** Three drawing methods were
   compared side by side in the same dark green: a custom view, a non-template `NSImage` in
   `button.image` (the most washed out, nearly invisible), and a coloured `attributedTitle`. All
   washed out, so the method doesn't matter; the fix had to be the colours plus a backdrop: the pill.
5. **macOS draws its own click highlight over the whole item, and it can't be turned off.**
   `(button.cell as? NSButtonCell)?.highlightsBy = []` had no effect on macOS 27.
6. **The slot (status item length) is one width for every screen.** The active screen lets drawing
   extend past the slot into the highlight's padding (the button doesn't clip; `clipsToBounds =
   false`); **other screens clip drawing at the slot's edges.**
7. The status item measured **22 pt** tall (`NSStatusBar.system.thickness` 22; the main screen's
   menu bar itself was 30 pt).
8. Offscreen renders (`Burnbar --snapshot`) always draw as the active screen and can't show the
   wash-out, so real menu bar checks need real screenshots of each screen.

## 6. Menu bar item design (in order)

1. The original brief asked for two switchable styles: a background pill or coloured text.
2. A temporary picker (4 backgrounds × 4 palettes) was used to compare options live on real bars.
3. **One design for both themes** was chosen over separate light and dark designs, for
   consistency: **a single pill behind the whole item.** The picker was then removed.
4. **Layout rules** (implemented in `StatusView.swift`):
   1. 8 pt horizontal padding, 3 pt vertical, measured to what is *visible*. The flame image has
      16 % empty space on each side (its ink spans x 16…84 of 100), so its frame is offset to match.
   2. Equal spacing between flame, S, divider and W: 6 pt gaps. The divider is a drawn 1 pt line;
      a "│" character with spaces had uneven side bearings.
   3. Full capsule: corner radius = half the height.
   4. Text centred on its cap height (not its line box); the flame centred too.
   5. Some breathing room from neighbouring menu bar items.
   6. The selected (menu open) state consistent with the normal state; see width, below.
   7. Width follows the text, recomputed on every render.
   With a 22 pt item and 3 pt vertical padding the flame is 16 pt (18 pt is the cap).
5. **Selected-state width.** Since the highlight can't be disabled, the pill is drawn past the slot
   so the highlight hugs it. A slider from −6 to +6 pt was tried: at 0 a visible ring remained; −4
   merged pill and highlight but crowded the neighbouring item and made the open state hard to see
   on a light pill; **−3 was chosen** (a thin, even ring when open). Implemented as slot = pill −
   3 pt each side (`overhang = 3`).
6. **Other screens chopped the pill's ends at −3**, because they clip at the slot. Fix: on
   other-screen passes the pill is drawn *inside* the slot (as at 0 pt). To keep the ends from
   looking tight, the inner gaps shrink from 6 to 5 pt there and the content is re-centred (about
   6.5 pt of end padding). The slider was removed once −3 was settled.
7. When the menu is open, the pill is also drawn slightly darker (its own pressed state) under
   macOS's highlight.
8. **Flame ("Ember gauge"):** the outline is always visible and the inside fills from the bottom to
   the session %: clip `y = 94 − 0.88 × session%` in the 100×100 SVG space. Originally a template
   image tinted by macOS; now drawn in the pill's colours so the **fill follows the session's
   green, amber or red**. Dimmed to 45 % when data is stale.

## 7. Colours

All are built-in defaults in `Palette.swift` (`ColourSlot.builtInHex` / `builtInInactiveHex`),
tuned colour by colour on real screens.

**Active screen in Light and Dark, and other screens in Dark:**

| Background | Border | Divider | Green | Amber | Red | Flame outline | Flame fill |
|---|---|---|---|---|---|---|---|
| `#253746` | `#435A6B` | `#8093A0` | `#55D68A` | `#FFC04D` | `#FF7070` | `#DCE4E8` | session colour |

**Other screens in Light:**

| Background | Border | Divider | Green | Amber | Red | Flame outline | Flame fill |
|---|---|---|---|---|---|---|---|
| `#000000` | `#52616D` | `#8196A7` | `#087C48` | `#A66A00` | `#C94A4A` | `#FFFFFF` | session colour |

- How it got there: a "Standard" palette on a translucent chip, then a series of slate backgrounds,
  then the tables above. Other screens in Light mode render the item differently (§5), so they got
  their own set.
- The stale grey switches between light and dark to suit the background's brightness.
- **"Customise Appearance…" (⌘,) was kept deliberately** so anyone can retune for their own
  wallpaper and displays. Hex per theme and per screen kind; a blank other-screens field uses the
  built-in other-screens colour where one exists, else the active-screen colour; a blank active
  field uses the built-in colour. Stored as `colour.<day|night>[.inactive].<slot>` in
  `com.burnbar.Burnbar` preferences. "Reset All to Defaults" restores the tables above.
- **The dropdown keeps its own light/dark colours** (light: `#1A7F37` / `#B35C00` / `#CF222E`;
  dark: `#3FD467` / `#FFC23D` / `#FF6B61`) because the bar's colours are tuned for a dark pill
  (amber `#FFC04D` is unreadable on a light menu).

## 8. Dropdown

- A SwiftUI panel (300 pt wide) inside the `NSMenu`: session and week gauges, exact reset times, an
  even-pace tick on the week bar, the weekly ideal and projection when ahead of pace (below), the
  warning line, other weekly limits, usage by surface, and last updated / next check / on battery.
- The week bar used to be thicker than the session bar because the 10 pt even-pace tick stretched
  it; the bars are pinned to 6 pt and the tick is an overlay.
- The "Notify Near Limits" hint is a small subtitle (macOS 14.4+) rather than part of the title,
  which had set the whole menu's width.
- Usage-by-surface groups use non-breaking spaces so "Claude Code 13%" never splits across lines.
- Notifications fire at 80 % and 95 % (session and week), once per window. If the permission prompt
  is dismissed, macOS records it as denied; enable Burnbar in System Settings › Notifications.
- Launch at Login is registered once, on the installed app's first run (`SMAppService`).

### Week pace text (3 Dec 2026)

Replaced the pace line under the week bar, "Pace ~153% at reset (over the limit) · even 65%" (and
"Pace: too early to tell — first 12 h after reset" during warm-up), with two pieces:

- **"(Should be at 65%)"** in the Week header, just left of the actual %, 11 pt secondary text.
  65 = the even pace now (`evenPaceNow`).
- **"Projected: 153% (at reset)"** below the reset line, capped at 999 %, coloured by the week's
  pace level as the old line was. The "At this rate you'll hit the limit ~…" line stays below it.

| Decision | Why |
|---|---|
| **Both appear only when the pace is known (≥ 12 h after the reset) and week % ≥ even pace + 3 points**, comparing unrounded values; otherwise neither (`Risk.WeekPace.showsIdeal`, `idealThreshold = 3`) | At or under the even pace there is nothing to act on, so the panel says nothing. In the first 12 h there is too little signal (§3), so "too early to tell" is gone rather than reworded. |
| **3 points** | A week is 168 h, so one point of even pace is 1.68 h and 3 points is about 5 h: less than one heavy afternoon ahead is noise. It also keeps the two numbers visibly apart: "(Should be at 65%) 66%" never appears. |
| **The projection uses the whole-week average; "At this rate" uses the recent burn rate** | They answer different questions. "Projected: X% (at reset)" is where the week lands if your usage since the reset continues, nights and weekends included: the same basis as the W colour (§3), so the number and the colour agree. "At this rate" is when the current burst (last 6 h) would hit the limit, shown only if before the reset. They can disagree, e.g. projected 92 % while a busy afternoon forecasts the limit on Friday evening; both are true. |
| **The Session gets no ideal and no projection** | Session usage comes in bursts inside 5 hours, so an even pace across the window describes nobody's use. The week is the real budget: running out of a session costs a few hours' wait, running out of the week costs days. |
| The even-pace tick on the week bar stays visible at all times, including the first 12 h | It's the quiet always-on reference; the text is the loud one. |

Consequence: the W colour can be amber or red with no projection shown. Amber by pace (projected
80–100 %) means you are under the even pace; red with no line means you are 0–3 points ahead, or
95 % is used while you are under it.

Checked on offscreen renders (`--snapshot`, Light and Dark, 88 % with 36 h left → "(Should be at
79%)" and "Projected: 112% (at reset)"; 71 % with the same reset → neither). The real menu is
covered in the PR's checklist.

## 9. App icon

The static "Ember gauge" design, placed on Apple's icon grid (824 px body on a 1024 px canvas),
rendered by `Burnbar --render-icon` and packed with `iconutil` in `install.sh`. macOS 26+ may show
it inside a grey rounded square because it isn't made with Icon Composer (which needs Xcode).

## 10. Engineering choices

- No third-party dependencies. Swift tools version 6.4 (what `swift package init` writes for that
  toolchain), Swift 6 strict concurrency. Minimum macOS 14 (originally for
  `NSMenuItem.sectionHeader`).
- `BurnbarCore` (pure logic, unit-tested: parsing, pace, forecast, formatting) is separate from
  the AppKit app. The suite was checked by deliberately breaking the weekly colour logic and
  confirming a test failed.
- Ad-hoc signed and installed to `~/Applications`. `install.sh` retries `open` once because
  LaunchServices returned error -600 right after the old copy quit.
- Distribution: a Mac App Store build looks infeasible, because the required App Sandbox blocks
  reading another app's Keychain item. A Developer ID–signed, notarised download would work; it
  hasn't been set up. Neither conclusion was checked against current Apple or Anthropic
  documentation.

## 11. Known gaps

Not verified on real hardware or live: the post-reset fetch, the 3-minute interval
at ≥ 80 %, greying after a real failed fetch, notification delivery, and the end padding of the
other-screens pill after the gap change in §6.6.

## 12. Usage timeline

Requirements and mocks: [PRD-usage-timeline.md](PRD-usage-timeline.md). Asked for: the exact
minute session usage jumped, how long it stayed flat, when it reset and how long it sat at 0 %.

| Decision | Why / evidence |
|---|---|
| **Timeline readings every 3 min by default; 3 or 5 min, or off** (menu › Timeline Readings, or the window's footer) | Every minute was the first default and hit the endpoint's rate limit (§13); every 2 minutes was 30 an hour, the limit itself, so the budget held back requests constantly. 3 min is 20 an hour, 8 under the budget, which leaves room for Refresh Now, wake and reset fetches, retries and relaunches. 5 min was considered as the default and rejected: on power the bar already reads every 5 min, so it would add detail only on battery or while locked. 10 min or slower was left out for the same reason. Stored 60 s and 120 s settings are migrated to 180 s. |
| The bar keeps its own schedule (§2); the fetch interval is the shorter of the two, and every reading updates both | No reason to fetch twice. The menu and the window both say the bar's schedule is separate. |
| Cost of 3-minute readings | ~480 calls a day (bar alone: 96–480), about 20 an hour against the endpoint's ~30. |
| Readings continue while the screen is locked when the timeline is on | Agents keep using the session while you're away. Sleep still pauses everything. |
| Append-only CSV (`usage-log.csv`, UTC ISO-8601, one ~90-byte line per reading), 30 days | Rewriting a JSON history every minute would have meant ~1 MB per write. The CSV is readable as is. Compacted at launch and once a day. |
| A change is placed at the first reading that shows it; readings further apart than 1.5 × the reading interval + 60 s are a gap (§13) | Room for timer tolerance and the hourly budget's occasional delay, so a gap means asleep, Burnbar not running, offline or rate-limited. A change after a gap is shown as "between A and B", and gap time counts as neither active nor idle. |
| Step chart (session line with soft fill), flat stretches labelled with level and duration, hover for exact minute, a table of every stretch | The user picked mock style A and wanted B's labels as well. |
| Orange session line, separate from the green/amber/red risk colours | It shows an amount over time, not a risk level. |
| **Orange only where there were readings; grey and dashed across a gap**, with no orange fill under it; no "level · duration" label over a stretch that lies wholly in a gap | The line used to run orange through gaps (Mac asleep, Burnbar not running, rate-limited), which read as "held at this level" when nothing was known; overnight it showed "49% · 12 h 22 m" over 12 hours without a reading. The grey line keeps the last known level visible. Checked on offscreen renders of the real 29 Nov log, Light and Dark, window and menu chart; not yet in the live window. |
| The menu shows the current 5-hour window (start to reset), not "the last 5 hours" | A reset can't fall in the middle of the current session. |
| **A "30 days" range** (3 Dec 2026) | People check usage against their billing month. 30 days is also all the log keeps (§3), so the window now reads 31 days (30 plus the reading before). Longer would mean keeping the log longer. |
| **Zoom on every range**: drag across the chart to zoom to that stretch, pinch about the pointer, sideways two-finger scroll (Shift-scroll with a mouse) to move, double-click or Zoom Out to leave; changing range resets it (`ChartZoom`, unit-tested) | Asked for on 7 days; it costs nothing more on the other ranges and matters most on 30. Drag works with a mouse, pinch and scroll with a trackpad. Narrowest zoom 30 min (ten 3-minute readings). SwiftUI on macOS 14 has no scroll-wheel handler outside a ScrollView, so scrolling uses a local event monitor limited to the chart. |
| The stats and the table follow the zoom; "Session now" stays the current level | They should describe what the chart shows, but a tile titled "now" must not show a past level. |
| **Time before the first reading is a gap** ("no readings", hatched) | On the real log, a 30-day range was blank for the 25 days before the log began, which read as no use. The same was true of 7 days on a new install. |
| Past 9 days, no jump dots; reset labels only where they clear the previous one; tick labels every 6 h up to 2½ days, then daily, then every 2, 3 or 7 days to fit; no label that would run off the right edge | Checked on offscreen renders of 30 days of synthetic readings: dots buried the line and reset labels ran together and off the edge. |
| Hover, "Biggest jump" and "last read" show the day as well as the time when it isn't today / the chart spans more than a day | "at 11:53 PM" is ambiguous over a week or a month. |
| Date formatters are cached (per template, locale and time zone) | Each one took ~0.1 ms to create and the table formats every stretch on each redraw, including every hover move and pinch frame: ~110 ms over 30 days of readings, ~3 ms cached. |

## 13. The usage endpoint's rate limit (measured 29 Nov 2026)

With readings every 60 s, the 24 h log showed 705 HTTP 429s:

- **Exactly 30 successful requests in each clock hour from 13:00 to 19:00**, with 28–29 429s in
  each. In steady state, successes alternated with 429s one minute apart.
- **After a renewal issued a new access token** (20:22), 34 requests in a row succeeded before the
  429s returned. The limit looks like about 30 requests per rolling hour per access token.
- The old back-off reset after each success, so the bar went grey roughly every other minute.

What was done:

| Change | Why |
|---|---|
| Scheduling keeps at most 28 requests in any rolling hour (`RequestBudget`, kept across relaunches: see below); Refresh Now waits when the budget is full | Stays under the limit with room to spare, so the bar stops greying out. |
| Fastest timeline reading is 2 min (30 an hour, trimmed by the budget); the stored 60 s setting is migrated to 120 s | The endpoint can't sustain 1 min. *Superseded the same day: 3 min (§12).* |
| A jump is shown as "between A and B" whenever the readings were more than 90 s apart | With 2-minute readings the exact minute isn't known. |
| Gaps start at 1.5 × the reading interval + 60 s | 2-minute readings delayed by the budget must not count as "asleep". |
| A 429 now logs `Retry-After`, any rate-limit headers and the start of the body | Not captured before; needed to confirm the limit's exact shape. |

Not verified live yet: whether Claude Code's own use of the endpoint shares the same budget.

**Follow-up, same evening:**

- **The budget is kept on disk** (`recent-requests.txt` next to the usage log, one Unix time per
  line, at most 28). In memory it started from zero on every relaunch while the server still
  counted the previous run's requests: right after an install the launch fetch and a Refresh Now
  both got 429s with "1" and "3 requests in the last hour" logged. The budget now also applies to
  the launch and wake fetches, and Refresh Now shows how long to wait when the hour is full.
- **What a 429 carries:** body `{"error":{"type":"rate_limit_error","message":"Rate limited. Please
  try again later."}}`, `retry-after: 0`, and no rate-limit headers. So the limit can only be
  measured from our own logs, and `Retry-After` gives no timing.
- **Not documented by Anthropic.** The endpoint is undocumented (§1). Public reports of the same
  429s, all without a stated limit: anthropics/claude-code#30930 (persistent 429 with
  `retry-after: 0`) and #31637 (closed as not planned; commenters measured different limits and
  saw a new access token get a fresh allowance, as we did at 20:22).
- Timeline readings moved to every 3 minutes and the bar's ≥ 80 % interval on power to 3 minutes
  (§2, §12), so nothing in Burnbar polls at 2 minutes any more.
