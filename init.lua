-- init.lua — Pyro TUI Tetris UI shell (UI only; rules live in engine.lua).
--
-- Loads as a Pyro main-VM plugin (`vm: "main"`, no permissions) and as a
-- plain LuaJIT chunk for tests: the chunk returns its module table, so a
-- test harness can `loadfile("init.lua")` + `setfenv` with a mocked `pyro`.
--
-- Gravity timing
-- --------------
-- Natural gravity is driven by `pyro.tui.set_interval` (main-VM TUI timer):
-- the Pyro window event loop wakes the callback, so the piece falls with no
-- key input and no busy waiting. The callback receives no arguments, so the
-- UI advances the engine with a DETERMINISTIC fixed timestep: exactly
-- TICK_DT = 0.05 s of gravity per interval (TICK_MS = 50 ms). Consequences:
--   * same key sequence => same game result (engine.tick is deterministic);
--   * when the app is busy and ticks coalesce, gravity slows down (one
--     catch-up tick per deadline), never bursts;
--   * if `pyro.tui.set_interval` is unavailable the plugin clearly declines:
--     the board still renders and keys still work, but nothing falls.
--
-- Original implementation (c) Pyro TUI Tetris contributors.

local ok_engine, engine = pcall(require, "engine")
if not ok_engine then engine = nil end

local M = {}

M.TICK_MS = 50      -- TUI timer interval (ms), within the clamped 16..60000
M.TICK_DT = 0.05    -- deterministic gravity seconds advanced per interval
M.COLS = 46
M.ROWS = 22

-- Piece color pairs (CGA/DOS indices, engine piece name -> {fg, ghost?}).
local COLORS = {
    I = { fg = 11, ghost = 3 },
    J = { fg = 9,  ghost = 1 },
    L = { fg = 14, ghost = 6 },
    O = { fg = 14, ghost = 6 },
    S = { fg = 10, ghost = 2 },
    T = { fg = 13, ghost = 5 },
    Z = { fg = 12, ghost = 4 },
}

local BLOCK = "\226\150\172"                  -- U+2588 full block
local SHADE = "\226\150\145\226\150\145"  -- U+2591 light shade x2 (ghost)

-- Playfield origin (1-based TUI coords) and side-panel column.
local BX, BY = 2, 1
local PANEL_X = 26

M._game = nil      -- engine.Game instance (exposed for tests)
M._timer = nil     -- active pyro.tui.set_interval id
M._open = false    -- UI session active
M._timer_ok = false -- set_interval available in this host
M._flash = nil     -- transient status line ("paused", errors, decline note)
-- Mid-game restart confirmation. Pyro key events carry no repeat flag
-- (lua_vm.rs dispatch_tui_key sets only key/text/ctrl/shift/alt), so held-key
-- autorepeat is indistinguishable from deliberate presses. R therefore only
-- ARMS a restart and Enter (a named key autorepeat can never forge) confirms
-- it; any other key cancels. Game over keeps instant R restart.
M._await_restart = false

local function tui() return pyro.tui end

local function cell_fill(cx, cy, name, fg)
    -- One board cell = two columns of blocks for a square aspect.
    tui().fill(BX + (cx - 1) * 2, BY + (cy - engine.HIDDEN_ROWS - 1), 2, 1,
        BLOCK, fg, 0)
end

M._draw = function()
    local g = M._game
    if not g then return end
    local t = tui()
    t.clear(7, 0)

    -- board frame + playfield (real signature: x, y, w, h, title, fg, bg)
    t.box(BX - 1, 0, engine.WIDTH * 2 + 2, engine.VISIBLE_ROWS + 1,
        "TETRIS", 8, 0)
    for y = engine.HIDDEN_ROWS + 1, engine.ROWS do
        for x = 1, engine.WIDTH do
            local kind = g.state.board[y][x]
            if kind then cell_fill(x, y, kind, COLORS[kind].fg) end
        end
    end

    if g.state.piece then
        -- ghost first so the real piece overdraws it when they overlap
        local gc = g:ghost_cells()
        local occupied = {}
        for _, c in ipairs(g:cells()) do
            occupied[c.x .. "," .. c.y] = true
        end
        for _, c in ipairs(gc) do
            if c.y > engine.HIDDEN_ROWS
                and not occupied[c.x .. "," .. c.y]
                and not g.state.board[c.y][c.x] then
                local col = COLORS[g.state.piece.name]
                t.print(BX + (c.x - 1) * 2, BY + (c.y - engine.HIDDEN_ROWS - 1),
                    SHADE, col.ghost, 0)
            end
        end
        for _, c in ipairs(g:cells()) do
            if c.y > engine.HIDDEN_ROWS then
                cell_fill(c.x, c.y, g.state.piece.name,
                    COLORS[g.state.piece.name].fg)
            end
        end
    end

    -- side panel
    local p = PANEL_X
    t.print(p, 1, "TETRIS", 15, 0)
    t.print(p, 2, "SCORE " .. g.state.score, 7, 0)
    t.print(p, 3, "LINES " .. g.state.lines, 7, 0)
    t.print(p, 4, "LEVEL " .. g.state.level, 7, 0)

    t.print(p, 6, "NEXT", 15, 0)
    for i = 1, math.min(5, #g.state.next) do
        local name = g.state.next[i]
        t.print(p, 6 + i, "\226\150\172\226\150\172 " .. name, COLORS[name].fg, 0)
    end

    t.print(p, 13, "HOLD", 15, 0)
    if g.state.held then
        local dimmed = g.state.can_hold and COLORS[g.state.held].fg or 8
        t.print(p, 14, "\226\150\172\226\150\172 " .. g.state.held, dimmed, 0)
    else
        t.print(p, 14, "--", 8, 0)
    end

    t.print(p, 16, "Arrows move/soft", 7, 0)
    t.print(p, 17, "Up/X rot CW Z CCW", 7, 0)
    t.print(p, 18, "Space drop  C hold", 7, 0)
    t.print(p, 19, "P pause R+Ent rst", 7, 0)
    t.print(p, 20, "Q quit", 7, 0)

    if M._flash then
        t.print(2, engine.VISIBLE_ROWS, M._flash, 14, 0)
    end
    if g.state.paused and not g.state.over then
        t.print(BX + 4, 10, " PAUSED ", 15, 1)
    end
    if M._await_restart and not g.state.over then
        t.print(BX + 1, 12, " ENTER = confirm restart ", 14, 1)
    end
    if g.state.over then
        t.print(BX + 2, 9, " GAME OVER ", 15, 4)
        t.print(BX + 2, 11, " R = replay ", 15, 1)
    end
end

-- Line-clear / level-up feedback, exactly once per real change: snapshot the
-- stable counters (lines, level) before each gravity tick or key action and
-- diff after. NEVER read state.last_clear: it persists until the next lock,
-- so a poller would repaint a stale message on every tick. Called with the
-- flash already owned by a more actionable note, that note simply wins.
M._flash_clears = function(before_lines, before_level)
    local s = M._game and M._game.state
    if not s then return end
    if s.level > before_level then
        M._flash = "LEVEL " .. s.level
    elseif s.lines > before_lines then
        local n = s.lines - before_lines
        if n == 4 then
            M._flash = "TETRIS!"
        elseif n == 1 then
            M._flash = "LINE CLEARED"
        else
            M._flash = n .. " LINES CLEARED"
        end
    end
end

-- Advance deterministic gravity quantum and repaint. Safe when closed/over:
-- engine.tick itself ignores paused/over states.
M._tick = function()
    if not M._open then return end
    local g = M._game
    if g and not g.state.over and not g.state.paused then
        local l, lv = g.state.lines, g.state.level
        g:tick(M.TICK_DT)
        M._flash_clears(l, lv)
    end
    M._draw()
end

M._close = function()
    if M._timer then
        tui().clear_interval(M._timer)
        M._timer = nil
    end
    M._open = false
    tui().close()
end

M._on_key = function(ev)
    local g = M._game
    if not g or not M._open then return end
    local k, txt = ev.key, ev.text
    -- Single-character controls are case-insensitive: the panel advertises
    -- "P pause R restart", and shifted keys or Caps Lock deliver "P"/"R".
    -- Some terminals deliver the character only in ev.key, so use that as a
    -- fallback when ev.text is absent.
    local ch
    if type(txt) == "string" and #txt == 1 then
        ch = txt:lower()
    elseif txt == nil and type(k) == "string" and #k == 1 then
        ch = k:lower()
    end
    M._flash = nil
    if ch == "q" or k == "Escape" then
        M._close()
        return
    end
    if k == "Enter" then
        -- Enter confirms an armed mid-game restart only; it does nothing
        -- else, so it stays free of control duties.
        if M._await_restart then
            M._await_restart = false
            g:restart()
            M._flash = "restarted"
        end
        M._draw()
        return
    end
    if ch == "r" then
        if g.state.over then
            M._await_restart = false
            g:restart()
            M._flash = "restarted"
        else
            M._await_restart = true
            M._flash = "restart? press Enter"
        end
        M._draw()
        return
    end
    -- Counter snapshot for clear detection (see _flash_clears). The Enter/r
    -- branches above already returned; they only ever lower the counters.
    local snap_lines, snap_level = g.state.lines, g.state.level
    -- Any other key cancels a pending confirmation (with a clear note) and
    -- still acts normally. A more actionable flash from the key's own action
    -- below (e.g. "hold unavailable") intentionally overrides the note.
    -- Suppressed at game over so the banner stays the only board message.
    if M._await_restart then
        M._await_restart = false
        if not g.state.over then M._flash = "restart cancelled" end
    end
    if ch == " " or k == "Space" then
        g:hard_drop()
    elseif k == "Left" then
        g:move(-1)
    elseif k == "Right" then
        g:move(1)
    elseif k == "Down" then
        g:soft_drop()
    elseif k == "Up" or ch == "x" then
        g:rotate(1)
    elseif ch == "z" then
        g:rotate(-1)
    elseif ch == "c" then
        if not g:hold() then M._flash = "hold unavailable" end
    elseif ch == "p" then
        -- toggle_pause is a no-op when over; skip the flash so a dead key
        -- never prints "resumed" under the game-over banner.
        if not g.state.over then
            M._flash = g:toggle_pause() and "paused" or "resumed"
        end
    end
    if not M._flash then M._flash_clears(snap_lines, snap_level) end
    M._draw()
end

M.open = function()
    if not engine then
        if pyro.alert then
            pyro.alert("Tetris", "engine.lua is missing next to init.lua.")
        end
        return
    end
    if M._open then M._close() end
    M._await_restart = false
    M._game = engine.new(os.time() % 2147483647)
    M._timer_ok = type(tui().set_interval) == "function"
    tui().open({ cols = M.COLS, rows = M.ROWS, title = "Tetris" }, M._on_key)
    M._open = true
    if M._timer_ok then
        M._timer = tui().set_interval(M.TICK_MS, M._tick)
    else
        M._flash = "no timer support: gravity disabled, keys work"
    end
    M._draw()
end

-- Capture hook: Pyro calls this on plugin deactivate/reload so a running
-- game never leaves an orphaned timer or overlay behind (the core also
-- drains timers defensively).
M.on_deactivate = function()
    if M._open then M._close() end
end

pyro.command("play", M.open, "Tetris: Play")

return M
