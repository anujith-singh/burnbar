# PRD: Usage timeline

Status: implemented on `feature/usage-timeline` (November 2026). Read with [DECISIONS.md](DECISIONS.md) §12.

## Problem

Session usage moves in jumps: 39 % → 50 % in five minutes when several agents run at once, then flat
for half an hour, then back to 0 % at the reset, then idle until the next message. Burnbar showed only
the current number. The user wants to see, to the minute:

- when it jumped, and by how much;
- how long it stayed flat after each jump;
- when the session reset;
- how long it sat at 0 % before the next jump.

A daily-totals chart was built first and rejected: it can't show any of this.

## Solution

| Piece | What it shows |
|---|---|
| **Usage Timeline window** (menu › Usage Timeline…, ⌘T) | Range: Session (the current 5-hour window), Today, 24 h, 7 days. A summary row: session now and how long it's been flat, active time and sessions, idle time and the longest idle stretch, the biggest jump. A step chart of session %: soft fill, a dot at each jump, each flat stretch labelled "88% · 2 h 8 m", idle (0 %) shaded and labelled, gaps hatched with the line grey and dashed across them, resets as dashed lines, the weekly % as a thin dashed line. Hover shows the exact minute, session and week %, when the level was reached, and how long it held. A table lists every stretch: From, To, Jump, Session, Held for. |
| **Menu** | A small chart of the current session window, from its start to its reset, under the Session gauge, with "flat at 39% for 9 m". |
| **Settings** | Timeline Readings: Every 3 Minutes (default), Every 5 Minutes, or Off. Set in the menu submenu or the window's footer. Off hides the charts and the window item. |

Mocks (made-up data): [window with hover](mocks/timeline-window-hover.png),
[stretch labels](mocks/timeline-window-labels.png), [menu](mocks/timeline-menu.png). The build combines
the two window styles: fill, labels and hover together.

## Readings

| Setting | Fetches | Notes |
|---|---|---|
| Every 3 minutes | ~480 a day, about 20 an hour (at most 28) | A jump is placed between two readings 3 minutes apart. Every minute, then every 2 minutes, were tried first; the endpoint allows about 30 requests an hour (DECISIONS §13) |
| Every 5 minutes | Same as the bar on power; more on battery | To within 5 minutes |
| Off | The bar's own schedule | 5 min on power, 15 on battery |

- **The menu bar keeps its own schedule.** Fetches happen at whichever interval is shorter, and every
  reading updates both the bar and the timeline. The menu and the window both say this.
- **No readings while the Mac sleeps.** A change found on waking is shown as "between A and B", and
  that time is hatched and counted as neither active nor idle.
- **Readings continue while the screen is locked** when the timeline is on, so agents running while
  you're away are captured.

## Data

- `~/Library/Application Support/Burnbar/usage-log.csv`: `time,session,session_resets_at,week,week_resets_at`,
  with UTC ISO-8601 times.
- One line is appended per reading (~90 bytes). Lines older than 30 days are dropped at launch and
  once a day.
- The old `samples.json` (48 h) is imported once on upgrade.

## Acceptance

1. Stretches start at the first reading showing the new level. Jumps, resets, gaps, the level at the
   range start and the summary all have unit tests (`TimelineTests.swift`).
2. The log appends, reads back, imports the legacy JSON once, and keeps 30 days on disk and 48 h in
   memory (unit tests).
3. The window updates every minute while open. Hover works. The table matches the chart.
4. Changing Timeline Readings takes effect immediately (check `next fetch in …` in the logs).
5. The bar's look and colours are unchanged.
