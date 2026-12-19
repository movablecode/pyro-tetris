# Pyro TUI Tetris

Tetris for the [Pyro](https://github.com/movablecode/pyro) editor's `pyro.tui`
subsystem: rules in a pure-Lua engine, UI in a Pyro main-VM plugin. No
permissions, no FFI, no fs/process dependencies.

![tetris screenshot](docs/screenshot.png)

**Requires Pyro >= 0.5.106** (`min_pyro` in the manifest): the plugin needs
the main-VM TUI timer API (`pyro.tui.set_interval` / `clear_interval`) for
idle gravity. On older Pyro builds the plugin still loads and declines
gracefully (see *Gravity timing*), but the game cannot fall.

## Files

| File                  | Role                                             |
| --------------------- | ------------------------------------------------ |
| `init.lua`            | UI shell: TUI rendering, keys, timer, lifecycle  |
| `engine.lua`          | Rules engine (seeded 7-bag, SRS kicks, scoring)  |
| `pyro-plugin.moon`    | Pyro plugin manifest (lazy, `vm: "main"`)        |
| `tests/test_ui.lua`   | UI tests against a mocked `pyro.tui` (LuaJIT)    |
| `tests/test_engine.lua` | Engine tests (LuaJIT + Lua 5.1)              |
| `ENGINE.md`           | Engine API reference                             |

## Install

Copy this whole directory so that it lands at
`<pyro dir>/plugins/installed/tetris/` (or `plugins/local/tetris/` for a
development checkout) — i.e. `pyro-plugin.moon`, `init.lua`, and `engine.lua`
must stay together inside a `tetris/` folder. Pyro's loader scopes `require`
to the plugin directory, so `require("engine")` always resolves to this
folder's `engine.lua` under the key `tetris::engine` and cannot clash with
other plugins.

Run **Tetris: Play** from the command palette (or via any key binding you map
to the `tetris:play` command).

## Controls

| Key(s)            | Action                          |
| ----------------- | ------------------------------- |
| Left / Right      | Move                            |
| Down              | Soft drop (+1 per cell)         |
| Up or `x`         | Rotate CW (SRS kicks)           |
| `z`               | Rotate CCW                      |
| Space             | Hard drop (+2 per cell, locks)  |
| `c`               | Hold swap (once per piece)      |
| `p`               | Pause / resume                  |
| `r` + Enter       | Restart (mid-game needs Enter; instant at game over) |
| `q` / Esc         | Close                           |

Single-letter controls are case-insensitive (`P` and `p` both pause; the
panel shows them uppercase), and characters delivered only through the key
event's `key` field (no `text`) still work.

To prevent accidental mid-game restarts, `r` while a game is in progress only
shows a confirm banner; **Enter** confirms and **any other key cancels** (and
still acts normally). Pyro key events carry no autorepeat flag, so `r` held
down can never restart a live game — confirmation requires the distinct Enter
key. At game over, `r` restarts instantly as before.

A one-line status message at the bottom of the board gives unobtrusive
feedback — `paused` / `resumed`, `restart? press Enter`, `restart cancelled`,
`restarted`, `hold unavailable` — cleared by the next key press. Line-clear
and level-up results (`LINE CLEARED`, `2 LINES CLEARED`, `TETRIS!`,
`LEVEL n`) are detected from stable score/lines/level counter deltas and
therefore appear exactly once per actual event, never repeatedly as the
status row repaints. The message never overlaps the pause or game-over
banners and shows nothing at game over.

The window shows the next queue (5), hold slot (dimmed when already used),
score/lines/level, a ghost landing outline, and pause / game-over banners.

## Gravity timing (documented behavior)

Natural gravity is driven by `pyro.tui.set_interval(ms, callback)` — the
Pyro main-VM TUI timer, which wakes from the window event loop
(`ControlFlow::WaitUntil`), so the piece falls with **no key input and no
busy waiting**, and stops redrawing when the game is closed.

The timer callback receives no arguments, so the UI advances the engine with
a **deterministic fixed timestep**: one `game:tick(0.05)` per 50 ms interval
(`init.lua` constants `TICK_MS` / `TICK_DT`).

* Same key sequence ⇒ same game (the engine's `tick(dt)` is deterministic).
* If the app is busy and intervals coalesce, the core runs exactly one
  catch-up callback — gravity visibly slows instead of bursting.
* If `pyro.tui.set_interval` is unavailable (Pyro < 0.5.106, below the
  manifest's `min_pyro`), the plugin **clearly declines**: the board and
  controls still render, a "no timer support" notice is shown, and nothing
  falls.

Timer lifecycle: opened once per game session, cleared on `q`/Esc close, on
reopen (`open` closes any previous session first), and via the plugin's
`on_deactivate` hook; Pyro's core additionally drains TUI timers on
close/reload/release as a safety net.

## Tests

From the repository root:

```sh
luajit tests/test_engine.lua   # engine rules (owned by engine slice)
lua5.1  tests/test_engine.lua  # same engine suite under Lua 5.1
luajit tests/test_ui.lua       # UI shell against a mocked pyro.tui
```

Current status: 35 engine tests and 29 UI tests (all pass under both
LuaJIT and Lua 5.1).

`tests/test_ui.lua` loads `init.lua` in a sandboxed environment with a mock
`pyro` table (recording draws, capturing the key callback, simulating timer
registration), so UI behavior — including the no-timer decline — is verified
without a running Pyro window.

## Real-window verification (Xvfb smoke, 2026-12-03)

Verified against a `--features shot` debug build (`dev/tui-timer` branch)
under Xvfb + xdotool, in an isolated run directory (`pyro` binary + this
plugin at `plugins/installed/tetris/` + a `pyro_keybindings.lua` mapping
`f8 = "tetris:play"`), with a file-logging probe timer injected into the
test copy of `init.lua` only.

Observed (probe log timestamps):

* F8 lazy-activates the plugin, opens the TUI, and tick #1 fires
  immediately.
* **Gravity with zero input:** piece `y` advanced 2→3→4→5→6→7 at exactly
  10 ticks × 0.05 s per row (50 ms interval), ~300 ticks over 5 idle
  seconds.
* Keys through the real event loop: Left×2 (`x` 3→1), soft drop, rotate,
  hard drop (score 0→2→24, next piece spawned).
* **Close (`q`) stops everything:** the tick counter showed a 5-tick gap
  across the 2 s closed window — zero callbacks while closed; the core also
  released the timer (`clear_interval` returned for timer id 1).
* **Reopen (F8) starts fresh:** new game (`score=0`), falling again, new
  timer id 2; second close released it cleanly.
* No errors on stderr.

Two test-harness lessons encoded here: timers registered *before*
`pyro.tui.open` are drained by design (a fresh session starts clean — so
`open()` must register the game timer itself, which it does), and the mock
must match the real `pyro.tui.box(x, y, w, h, title, fg, bg)` signature —
the real-window run caught a missing `title` argument that a lenient mock
had missed (fixed in `init.lua`).

## Release package

Current version: **0.1.2** (changes over 0.1.1, all rendering-level: board,
ghost, next and hold cells are painted as 2x1 space fills on colored
backgrounds instead of U+2588/U+2591 glyphs — host-font-independent solid
blocks and a muted dark-background ghost; the board frame's bottom border no
longer paints through the last playfield row (frame height `VISIBLE_ROWS+2`);
status flashes moved to their own row below the frame. Earlier 0.1.1 UI-level
changes: case-insensitive single-letter controls; Enter-confirmed mid-game
restart; status-line feedback for pause/resume/restart/hold; line-clear and
level-up messages shown exactly once per event). No gameplay, engine, or
packaging-format changes.

The release artifact is a `.tar.gz` whose entries sit under a single
`tetris/` wrapper folder containing `pyro-plugin.moon` at its root:

```
tetris/pyro-plugin.moon
tetris/init.lua
tetris/engine.lua
tetris/ENGINE.md
tetris/README.md
tetris/LICENSE
tetris/tests/...
```

This matches Pyro's installer (`package_mgr::extract_archive_to_dir`):
files land in `plugins/installed/tetris/` named from the manifest `name`,
and a single wrapper folder holding `pyro-plugin.moon` is promoted
correctly (GitHub auto-generated tag tarballs would also work via the same
rule). For index publication, `tarball_url` must end in `.tar.gz`, `.tgz`,
or `.zip` (the installer infers the format from the lowercased URL suffix,
defaulting to `tar.gz`), and the index `sha256` is verified against the
downloaded bytes.

## Status / roadmap

* Playable single-player; keys repeat per press (no auto-repeat on hold).
* Seed comes from `os.time()` at open; `engine.new(seed)` supports fixed
  seeds for replays/tests.

Original implementation (c) Pyro TUI Tetris contributors (MIT, see LICENSE).
