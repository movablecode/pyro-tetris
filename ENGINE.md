# Pyro TUI Tetris — Rules Engine API

`engine.lua` is the pure-Lua game core: no UI, no dependencies, no globals.
It must run on LuaJIT and Lua 5.1 (no 5.3 syntax, no `bit` library).

Load with `local engine = require("engine")`. All tests:
`luajit tests/test_engine.lua` (must also pass under `lua5.1`).

## Coordinates & board

- `engine.WIDTH = 10`, `engine.VISIBLE_ROWS = 20`, `engine.HIDDEN_ROWS = 2`,
  `engine.ROWS = 22`. Two hidden spawn-buffer rows on top.
- 1-based, top-down: `board[y][x]`, `x` 1..10, `y` 1..22. Visible field is
  `y = 3..22`. Cells above row 1 are collisions (bounded buffer).
- `board[y][x]` is `nil` (empty) or a piece-name string (locked).
  Rows are plain tables; read via `state.board` **each frame** (rebuilt on
  line clears/restart).
- Pieces: `"I" "J" "L" "O" "S" "T" "Z"` (`engine.PIECE_NAMES`). Rotation
  states 1..4 = spawn / CW(R) / 180 / CCW(L). A piece is `{name,x,y,rot}`
  where `x,y` is its bounding-box top-left.

## Constructing

- `engine.new(seed)` → game instance. Same seed ⇒ byte-identical piece
  sequence (xorshift32 RNG + Fisher–Yates 7-bag; each consecutive 7 pieces
  are all seven tetrominoes).
- `game:restart([seed])` — fresh game on the same instance; keeps the
  `state` table identity. Omitted seed reuses `state.seed` (updated by a
  previous explicit-seed restart).

## State (`game.state`)

`board`, `piece` (or nil when over), `next` (upcoming names, always ≥
`engine.NEXT_MIN = 5` while a piece is live), `held`, `can_hold`,
`score`, `lines`, `level`, `last_clear`, `over`, `paused`, `seed`,
`drop_timer`, `lock_timer`, `resets`.

Game over: `state.over = true` when a spawn collides or a piece locks
above the ceiling; `piece` is still reported for the death frame. All
input and `tick` are then ignored.

## Input (all return quickly; refuse with `false`/`0` when over/paused)

- `game:move(dx)` → bool — lateral shift.
- `game:rotate(dir)` → bool — `dir=1` CW, `-1` (or any negative) CCW; full
  state restored when every kick test collides.
- `game:soft_drop()` → bool — one row, +`SOFT_DROP_SCORE`(1) per cell,
  resets the gravity timer.
- `game:hard_drop()` → cells dropped — lands and locks immediately,
  +`HARD_DROP_SCORE`(2) per cell, clears lines, spawns next.
- `game:hold()` → bool — swap piece with `held` (`nil` = free first hold).
  Once per piece: re-armed only on the next natural lock-spawn. A refused
  call changes nothing. Spawn collision (incl. from hold) tops out.
- `game:toggle_pause()` → new `paused` value; ignored after game over.
  While paused: `tick`, `move`, `rotate`, drops, `hold` all refuse.

## Timing

- `game:tick(dt)` — advance gravity + lock delay by `dt` **seconds**;
  caller supplies real time; fully deterministic for the same dt sequence.
  Carries timer remainder (a huge dt can fall several rows).
- `engine.gravity_interval(level)` — seconds per row,
  `(0.8 - 0.007*(lv-1))^(lv-1)`, clamped to levels 1–20, floor 0.02 s.
- Lock delay: grounded pieces lock `engine.LOCK_DELAY = 0.5` s after
  landing. Successful `move`/`rotate` while grounded restart the timer,
  at most `engine.MAX_RESETS = 15` times; past the cap moves stay legal
  but never restart the timer (piece locks on its original schedule).
  Falling to a new row always refreshes the lock window.

## Scoring

- Clear table `engine.SCORE_TABLE = {[0]=0,100,300,500,800}` (single…tetris),
  **multiplied by the level before the clear**; `state.last_clear` reports
  the last lock's line count.
- `state.lines += cleared`; `state.level = lines // 10 + 1`.
- Soft/hard drop points as above. (No combos/back-to-back/T-spin bonuses yet.)

## Queries

- `game:cells([piece])` → 4 absolute `{x,y}` cells (current piece by default).
- `game:ghost_cells()` → absolute cells of the landing position for the
  current `x`/`rot` (= current cells when grounded, `{}` when not live).
  Never moves the piece.
- `game:collides([piece])` → bool (walls, floor, ceiling buffer, stack).
- `engine.cells(name, rot, x, y)` → pure cell transform.
- `engine.SHAPES`, `engine.KICKS_JLSTZ`, `engine.KICKS_I` exported read-only.

## Rotation system

Canonical SRS: per-transition kick tables for J L S T Z and a separate table
for I (5 tests; offsets `{dx, dz}`, `dz` positive **up**, applied as
`y - dz`). O is invariant: identical cells in all states, only the (0,0)
test. Full-field property: every piece rotates freely in the open.

## Testing & invariants

- `luajit tests/test_engine.lua` — 35 tests, exit 0 on success; also run
  `lua5.1 tests/test_engine.lua`.
- Determinism: identical seeds ⇒ identical sequences/restarts.
- Public API stability: additive changes only; document removals here first.

## Deferred (not implemented)

Spawn/movement delay & DAS, combos, back-to-back, T-spin scoring,
Hold-to-queue previews beyond `next`, lock-hsound events. The UI phase
renders `state.board`, `cells()`, `ghost_cells()`, `next`, `score/lines/level`
and feeds key events into the input calls above.
