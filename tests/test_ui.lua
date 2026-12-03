-- tests/test_ui.lua — UI-only tests for init.lua with a mocked pyro.tui.
-- Never touches engine internals beyond its public API, and never requires
-- the real Pyro binary. Run from repo root: luajit tests/test_ui.lua
package.path = "./?.lua;" .. package.path

local fails = 0
local function t(name, fn)
    local ok, err = pcall(fn)
    if ok then
        print("ok   " .. name)
    else
        fails = fails + 1
        print("FAIL " .. name .. ": " .. tostring(err))
    end
end
local function eq(a, b, msg)
    if a ~= b then
        error((msg and msg .. ": " or "") .. "expected " .. tostring(b) ..
            ", got " .. tostring(a), 2)
    end
end
local function truthy(a, msg)
    if not a then error(msg or "expected truthy", 2) end
end

-- ---- pyro.tui mock --------------------------------------------------------

local function make_mock(opts)
    opts = opts or {}
    local mock = {
        drawn = {},       -- list of {op, ...} every draw call appended
        opens = 0, closes = 0,
        timers = {}, next_timer = 1, cleared = {},
        alerts = {},
        command_name = nil,
    }
    local tui = {}
    local function rec(op, ...)
        mock.drawn[#mock.drawn + 1] = { op = op, ... }
    end
    function tui.open(t, cb) mock.opens = mock.opens + 1; mock.last_open = t; mock.on_key = cb end
    function tui.close() mock.closes = mock.closes + 1 end
    function tui.size() return 46, 22 end
    function tui.clear() rec("clear") end
    function tui.print(x, y, text, fg, bg) rec("print", x, y, text, fg, bg) end
    function tui.fill(x, y, w, h, ch, fg, bg) rec("fill", x, y, w, h, ch, fg, bg) end
    function tui.box(x, y, w, h, fg, bg) rec("box", x, y, w, h, fg, bg) end
    function tui.hline() end
    function tui.vline() end
    if not opts.no_timers then
        function tui.set_interval(ms, cb)
            local id = mock.next_timer
            mock.next_timer = mock.next_timer + 1
            mock.timers[id] = { ms = ms, cb = cb }
            return id
        end
        function tui.clear_interval(id)
            local had = mock.timers[id] ~= nil
            mock.timers[id] = nil
            mock.cleared[#mock.cleared + 1] = id
            return had
        end
    end
    local pyro = {
        tui = tui,
        alert = function(title, body)
            mock.alerts[#mock.alerts + 1] = title .. "|" .. body
        end,
        command = function(name, fn, desc)
            mock.command_name = name
            mock.command_fn = fn
        end,
    }
    mock.pyro = pyro
    return mock
end

-- Load init.lua fresh with a given mock; returns module table + mock.
local function load_ui(opts)
    local mock = make_mock(opts)
    local env = setmetatable({ pyro = mock.pyro, os = os, package = package },
        { __index = _G })
    local chunk = assert(loadfile("init.lua"))
    setfenv(chunk, env)
    local M = chunk()
    return M, mock
end

local function tick_count(mock)
    local n = 0
    for _, timer in pairs(mock.timers) do n = n + 1 end
    return n
end

-- ---- tests ----------------------------------------------------------------

t("plugin registers play command and does not auto-open", function()
    local M, mock = load_ui()
    eq(mock.command_name, "play")
    eq(mock.opens, 0)
    eq(tick_count(mock), 0)
end)

t("open() opens TUI, registers one 50ms interval, draws board+panel", function()
    local M, mock = load_ui()
    mock.command_fn()
    eq(mock.opens, 1)
    eq(tick_count(mock), 1)
    local timer = mock.timers[1]
    eq(timer.ms, 50)
    -- frame + score/next/hold texts present
    local texts = {}
    for _, d in ipairs(mock.drawn) do
        if d.op == "print" then texts[d[3]] = true end
    end
    truthy(texts["TETRIS"], "title")
    truthy(texts["NEXT"], "next queue label")
    truthy(texts["HOLD"], "hold label")
    truthy(texts["SCORE 0"], "score")
    truthy(texts["LEVEL 1"], "level")
    -- control instructions drawn
    truthy(texts["Q quit"], "instructions")
end)

t("interval gravity: piece falls with no input; deterministic dt", function()
    local M, mock = load_ui()
    mock.command_fn()
    local g = M._game
    local y0 = g.state.piece.y
    -- 20 ticks = 1.0 s; level-1 interval is 0.8 s => at least one row.
    for _ = 1, 20 do mock.timers[1].cb() end
    truthy(g.state.piece.y > y0, "piece should have fallen")
    -- deterministic: same dt sequence on a fresh same-seed game matches y
    local engine = require("engine")
    local g2 = engine.new(g.state.seed)
    for _ = 1, 20 do g2:tick(M.TICK_DT) end
    eq(g.state.piece.y, g2.state.piece.y, "UI dt must equal engine.tick(0.05)")
end)

t("keys: move, soft/hard drop, rotate, hold, pause, restart", function()
    local M, mock = load_ui()
    mock.command_fn()
    local g, k = M._game, mock.on_key
    local x0 = g.state.piece.x
    k({ key = "Left" });  eq(g.state.piece.x, x0 - 1)
    k({ key = "Right" }); eq(g.state.piece.x, x0)
    local y0 = g.state.piece.y
    k({ key = "Down" });  eq(g.state.piece.y, y0 + 1)
    local rot = g.state.piece.rot
    k({ text = "x" });    eq(g.state.piece.rot, rot % 4 + 1)
    k({ text = "z" });    eq(g.state.piece.rot, rot)
    local held_name = g.state.piece.name
    k({ text = "c" });    eq(g.state.held, held_name)
    k({ text = "p" });    truthy(g.state.paused, "paused")
    k({ text = "r" });    truthy(g.state.paused, "armed restart does not fire")
    k({ key = "Enter" }); eq(g.state.score, 0); eq(g.state.paused, false)
    -- hard drop locks a piece => board gains cells
    local before = 0
    for y = 1, 22 do for x = 1, 10 do
        if g.state.board[y][x] then before = before + 1 end
    end end
    k({ key = "Space", text = " " })
    local after = 0
    for y = 1, 22 do for x = 1, 10 do
        if g.state.board[y][x] then after = after + 1 end
    end end
    truthy(after > before, "hard drop must lock cells")
    truthy(g.state.score >= 0 and g.state.next[1] ~= nil, "next queue alive")
end)

t("pause stops timer gravity but keeps drawing", function()
    local M, mock = load_ui()
    mock.command_fn()
    local g, k = M._game, mock.on_key
    k({ text = "p" })
    local y0, drops = g.state.piece.y, g.state.drop_timer
    for _ = 1, 30 do mock.timers[1].cb() end
    eq(g.state.piece.y, y0)
    eq(g.state.drop_timer, drops)
end)

t("ghost and next/hold are drawn every frame", function()
    local M, mock = load_ui()
    mock.command_fn()
    local g = M._game
    -- ghost cells render as solid dark-background fills (2x1, space glyph)
    mock.drawn = {}
    M._draw()
    local engine = require("engine")
    local COLORS_GHOST = { I = 3, J = 1, L = 6, O = 6, S = 2, T = 5, Z = 4 }
    local ghost_fills, piece_fills = 0, 0
    local occupied = {}
    for _, c in ipairs(g:cells()) do occupied[c.x .. "," .. c.y] = true end
    for _, c in ipairs(g:ghost_cells()) do
        if c.y > engine.HIDDEN_ROWS and not occupied[c.x .. "," .. c.y]
            and not g.state.board[c.y][c.x] then
            local gx = 2 + (c.x - 1) * 2
            local gy = 1 + (c.y - engine.HIDDEN_ROWS - 1)
            for _, d in ipairs(mock.drawn) do
                if d.op == "fill" and d[1] == gx and d[2] == gy and d[3] == 2
                    and d[4] == 1 and d[5] == " " and d[7] == COLORS_GHOST[g.state.piece.name] then
                    ghost_fills = ghost_fills + 1
                end
            end
        end
    end
    for _, d in ipairs(mock.drawn) do
        if d.op == "fill" and d[3] == 2 and d[4] == 1 then piece_fills = piece_fills + 1 end
    end
    local ghost_expected = 0
    for _, c in ipairs(g:ghost_cells()) do
        if c.y > engine.HIDDEN_ROWS and not occupied[c.x .. "," .. c.y]
            and not g.state.board[c.y][c.x] then ghost_expected = ghost_expected + 1 end
    end
    eq(ghost_fills, ghost_expected, "every off-piece ghost cell is a dark solid fill")
    truthy(piece_fills >= 2, "piece/board cells filled (spawn row may hide some)")
    eq(#g.state.next >= 5, true, "next queue visible data")
end)

t("close via q: clears interval, closes TUI, timers stop gravity", function()
    local M, mock = load_ui()
    mock.command_fn()
    local g = M._game
    mock.on_key({ key = "Escape" })
    eq(mock.closes, 1)
    eq(tick_count(mock), 0)
    eq(mock.cleared[1], 1)
    local y0 = g.state.piece.y
    -- timer idempotence: firing the (cleared) callback must not advance
    mock.timers[1] = { ms = 50, cb = function() M._tick() end }
    for _ = 1, 30 do M._tick() end
    eq(g.state.piece.y, y0, "closed UI must not advance gravity")
end)

t("reopen: old timer cleared, exactly one timer remains, fresh game", function()
    local M, mock = load_ui()
    mock.command_fn()
    local seed1 = M._game.state.seed
    mock.command_fn() -- reopen while open
    eq(mock.closes, 1, "reopen closes previous session")
    eq(tick_count(mock), 1, "exactly one live timer after reopen")
    eq(mock.cleared[1], 1, "previous interval cleared")
    truthy(M._game ~= nil)
    eq(M._game.state.score, 0, "fresh game on reopen")
end)

t("on_deactivate closes UI and clears timer", function()
    local M, mock = load_ui()
    mock.command_fn()
    M.on_deactivate()
    eq(mock.closes, 1)
    eq(tick_count(mock), 0)
end)

t("missing timer API: declines clearly, keys still work, no timer made",
function()
    local M, mock = load_ui({ no_timers = true })
    mock.command_fn()
    eq(mock.opens, 1, "TUI still opens")
    eq(tick_count(mock), 0, "no timers when unsupported")
    local found = false
    for _, d in ipairs(mock.drawn) do
        if d.op == "print" and type(d[3]) == "string" and d[3]:find("no timer support") then
            found = true
        end
    end
    truthy(found, "visible decline message")
    local g = M._game
    local x0 = g.state.piece.x
    mock.on_key({ key = "Left" })
    eq(g.state.piece.x, x0 - 1, "input still works")
    -- nothing can fall: no live timer exists, so _tick is never scheduled
    eq(tick_count(mock), 0, "still no timers")
    eq(g.state.piece.y, 2, "piece has not fallen without timers")
end)

t("game over state is drawn and R restarts", function()
    local M, mock = load_ui()
    mock.command_fn()
    local g = M._game
    g.state.over = true
    mock.drawn = {}
    M._draw()
    local over = false
    for _, d in ipairs(mock.drawn) do
        if d.op == "print" and d[3] == " GAME OVER " then over = true end
    end
    truthy(over, "game over banner")
    mock.on_key({ text = "r" })
    eq(g.state.over, false, "restart clears over")
    eq(g.state.score, 0)
end)

t("uppercase keys work: P pause, R restart, C hold, X/Z rotate (panel advertises uppercase)",
function()
    local M, mock = load_ui()
    mock.command_fn()
    local g, k = M._game, mock.on_key
    k({ text = "P" })
    truthy(g.state.paused, "shift+p must pause")
    local y0, drops = g.state.piece.y, g.state.drop_timer
    for _ = 1, 30 do mock.timers[1].cb() end
    eq(g.state.piece.y, y0, "still paused via uppercase")
    eq(g.state.drop_timer, drops)
    k({ text = "P" })
    eq(g.state.paused, false, "shift+p again resumes")
    local to_hold = g.state.piece.name
    k({ text = "C" })
    eq(g.state.held, to_hold, "shift+c holds")
    local rot = g.state.piece.rot
    k({ text = "X" })
    eq(g.state.piece.rot, rot % 4 + 1, "shift+x rotates CW")
    k({ text = "Z" })
    eq(g.state.piece.rot, rot, "shift+z rotates back CCW")
    eq(g.state.can_hold, false, "hold consumed")
    k({ text = "R" })
    eq(M._await_restart, true, "uppercase R only arms confirmation")
    eq(g.state.can_hold, false, "not restarted yet")
    k({ key = "Enter" })
    eq(M._await_restart, false, "confirmation consumed")
    eq(g.state.can_hold, true, "Enter confirms: restarted")
    eq(g.state.score, 0)
    eq(g.state.can_hold, true, "restart resets hold")
end)

t("character keys delivered only via ev.key (no ev.text) are handled",
function()
    local M, mock = load_ui()
    mock.command_fn()
    local g, k = M._game, mock.on_key
    local rot = g.state.piece.rot
    k({ key = "x" })
    eq(g.state.piece.rot, rot % 4 + 1, "x via key field rotates")
    k({ key = "P" })
    truthy(g.state.paused, "P via key field pauses")
    k({ key = "p" })
    eq(g.state.paused, false, "p via key field resumes")
    k({ key = "r" })
    eq(g.state.score, 0, "r via key field restarts")
end)

t("uppercase Q closes: clears interval and closes TUI", function()
    local M, mock = load_ui()
    mock.command_fn()
    mock.on_key({ text = "Q" })
    eq(mock.closes, 1)
    eq(tick_count(mock), 0)
    eq(mock.cleared[1], 1, "interval cleared")
    -- and via key-only event
    mock.command_fn()
    mock.on_key({ key = "Q" })
    eq(mock.closes, 2, "Q via key field closes too")
end)

t("unknown keys are ignored: state unchanged, UI stays open", function()
    local M, mock = load_ui()
    mock.command_fn()
    local g = M._game
    local snapshot = { x = g.state.piece.x, y = g.state.piece.y,
        rot = g.state.piece.rot, score = g.state.score }
    for _, ev in ipairs({ { text = "m" }, { text = "M" }, { key = "F1" },
        { text = "P " }, { key = "p", text = "pP" } }) do
        mock.on_key(ev)
    end
    eq(mock.closes, 0, "no close on unknown key")
    eq(g.state.paused, false, "multi-char text like 'P ' is not pause")
    eq(g.state.piece.x, snapshot.x)
    eq(g.state.piece.y, snapshot.y)
    eq(g.state.piece.rot, snapshot.rot)
end)

t("mid-game R arms confirmation; Enter confirms; score/lines reset only then",
function()
    local M, mock = load_ui()
    mock.command_fn()
    local g, k = M._game, mock.on_key
    -- build a little state: one hard drop => score > 0, board filled
    k({ key = "Space", text = " " })
    truthy(g.state.score > 0, "have score before restart attempt")
    k({ text = "r" })
    eq(M._await_restart, true, "R arms")
    truthy(g.state.score > 0, "mid-game R must NOT restart immediately")
    -- prompt is drawn
    mock.drawn = {}
    M._draw()
    local prompt = false
    for _, d in ipairs(mock.drawn) do
        if d.op == "print" and type(d[3]) == "string" and d[3]:find("confirm restart") then
            prompt = true
        end
    end
    truthy(prompt, "confirm banner drawn")
    k({ key = "Enter" })
    eq(g.state.score, 0, "Enter confirms restart")
    eq(M._await_restart, false, "flag cleared after confirm")
end)

t("any other key cancels the pending restart and still acts", function()
    local M, mock = load_ui()
    mock.command_fn()
    local g, k = M._game, mock.on_key
    k({ key = "Space", text = " " })
    local score_before = g.state.score
    k({ text = "r" })
    eq(M._await_restart, true)
    local x0 = g.state.piece.x
    k({ key = "Left" })
    eq(M._await_restart, false, "Left cancelled confirmation")
    eq(g.state.piece.x, x0 - 1, "Left still acted")
    eq(g.state.score, score_before, "no restart happened")
    -- Enter after cancel does nothing (no stale confirmation)
    k({ key = "Enter" })
    eq(g.state.score, score_before, "Enter without arming is inert")
    -- pause also cancels and keeps pause behavior intact
    k({ text = "r" })
    k({ text = "p" })
    eq(M._await_restart, false, "pause cancels confirmation")
    truthy(g.state.paused, "pause still works")
    eq(g.state.score, score_before, "still no restart while paused")
end)

t("held-key autorepeat of R never restarts (no repeat flag exists in events)",
function()
    local M, mock = load_ui()
    mock.command_fn()
    local g, k = M._game, mock.on_key
    k({ key = "Space", text = " " })
    local score_before = g.state.score
    -- 200 autorepeat-style identical events (text present AND key-only form)
    for _ = 1, 100 do k({ text = "r" }) end
    for _ = 1, 100 do k({ key = "r" }) end
    eq(g.state.score, score_before, "R autorepeat must not restart mid-game")
    eq(M._await_restart, true, "still merely armed")
    -- gravity keeps running while armed (no input lock)
    local y0 = g.state.piece.y
    for _ = 1, 30 do mock.timers[1].cb() end
    truthy(g.state.piece.y > y0, "game stays live while confirmation pending")
end)

t("game over keeps instant R restart; confirmation state does not leak", function()
    local M, mock = load_ui()
    mock.command_fn()
    local g, k = M._game, mock.on_key
    k({ text = "r" })                 -- arm mid-game
    g.state.over = true               -- then die with confirmation pending
    k({ text = "r" })                 -- instant restart expected, no Enter
    eq(g.state.over, false, "instant restart at game over")
    eq(g.state.score, 0)
    eq(M._await_restart, false, "instant path clears stale confirmation")
    -- reopen resets a pending confirmation too
    k({ text = "r" })
    eq(M._await_restart, true)
    mock.command_fn()
    eq(M._await_restart, false, "reopen clears confirmation")
end)

t("Enter key event shape from Pyro (key=Enter, no text) confirms", function()
    local M, mock = load_ui()
    mock.command_fn()
    local g, k = M._game, mock.on_key
    k({ key = "Space", text = " " })
    k({ text = "r" })
    -- exact shape dispatch_tui_key produces for NamedKey::Enter: key set,
    -- text absent.
    k({ key = "Enter" })
    eq(g.state.score, 0, "key=Enter with no text confirms")
end)

-- collect printed texts from recorded draws (mock.drawn)
local function printed_texts(mock)
    local texts = {}
    for _, d in ipairs(mock.drawn) do
        if d.op == "print" and type(d[3]) == "string" then texts[#texts + 1] = d[3] end
    end
    return texts
end

t("status feedback: p shows paused, second p shows resumed, overlay intact",
function()
    local M, mock = load_ui()
    mock.command_fn()
    local g, k = M._game, mock.on_key
    k({ text = "p" })
    eq(M._flash, "paused", "pause flash")
    mock.drawn = {}
    M._draw()
    local texts = printed_texts(mock)
    local flash_row, overlay = false, false
    for _, d in ipairs(mock.drawn) do
        if d.op == "print" and d[3] == "paused" and d[2] == M.FLASH_ROW then
            flash_row = true
        end
        if d.op == "print" and d[3] == " PAUSED " then overlay = true end
    end
    truthy(flash_row, "flash drawn on status row")
    truthy(overlay, "board overlay preserved alongside flash")
    k({ text = "p" })
    eq(M._flash, "resumed", "resume flash")
    eq(g.state.paused, false, "pause behavior unchanged")
end)

t("cancel-and-act shows 'restart cancelled' feedback", function()
    local M, mock = load_ui()
    mock.command_fn()
    local g, k = M._game, mock.on_key
    k({ key = "Space", text = " " })
    k({ text = "r" })
    eq(M._flash, "restart? press Enter", "arm flash")
    local x0, score0 = g.state.piece.x, g.state.score
    k({ key = "Left" })
    eq(M._flash, "restart cancelled", "cancel feedback")
    eq(g.state.piece.x, x0 - 1, "cancel-and-act: Left moved")
    eq(g.state.score, score0, "no restart")
    eq(M._await_restart, false)
    -- next unrelated key leaves no stale flash text behind
    k({ text = "p" })
    eq(M._flash, "paused", "flash belongs to newest key")
end)

t("more actionable flash wins: cancel + hold unavailable in one press",
function()
    local M, mock = load_ui()
    mock.command_fn()
    local k = mock.on_key
    k({ text = "c" })            -- consume hold
    k({ text = "r" })            -- arm
    k({ text = "c" })            -- cancels AND hold fails
    eq(M._flash, "hold unavailable", "action flash overrides cancel note")
    eq(M._await_restart, false, "still cancelled")
end)

t("no misleading feedback at game over; banner not masked", function()
    local M, mock = load_ui()
    mock.command_fn()
    local g, k = M._game, mock.on_key
    k({ text = "r" })            -- arm mid-game
    g.state.over = true
    k({ text = "p" })            -- dead key under game over
    eq(M._flash, nil, "no paused/resumed flash at game over")
    eq(g.state.paused, false)
    k({ text = "m" })            -- cancels, but note suppressed at over
    eq(M._await_restart, false, "still cancelled")
    eq(M._flash, nil, "no cancel note at game over")
    mock.drawn = {}
    M._draw()
    local banner = false
    for _, d in ipairs(mock.drawn) do
        if d.op == "print" and d[3] == " GAME OVER " then banner = true end
    end
    truthy(banner, "game-over banner intact")
    k({ text = "r" })            -- instant restart path still works
    eq(g.state.over, false)
    eq(M._flash, "restarted")
end)

t("Enter without pending confirmation is silent and inert", function()
    local M, mock = load_ui()
    mock.command_fn()
    local g, k = M._game, mock.on_key
    k({ key = "Space", text = " " })
    local score = g.state.score
    M._flash = nil
    k({ key = "Enter" })
    eq(M._flash, nil, "no flash")
    eq(g.state.score, score, "inert")
end)

-- Force a guaranteed bottom-row line clear: fill row ROWS everywhere EXCEPT
-- the columns the current piece's bottom cells would occupy, then lower the
-- piece so its bottom row lands exactly on ROWS. The next lock clears one
-- line deterministically for any piece/seed. Uses only public state/methods
-- the UI itself already reads (state.board, state.piece, g:cells()).
local function arm_bottom_clear(g)
    local engine = require("engine")
    local maxy = 0
    for _, c in ipairs(g:cells()) do if c.y > maxy then maxy = c.y end end
    local gap = {}
    for _, c in ipairs(g:cells()) do
        if c.y == maxy then gap[c.x] = true end
    end
    local row = engine.ROWS
    for x = 1, engine.WIDTH do
        g.state.board[row][x] = (not gap[x]) and "I" or nil
    end
    g.state.piece.y = g.state.piece.y + (row - maxy)
end

t("line clear reported once per real clear, never from stale last_clear",
function()
    local M, mock = load_ui()
    mock.command_fn()
    local g, k = M._game, mock.on_key
    arm_bottom_clear(g)
    k({ key = "Space", text = " " })
    eq(g.state.lines, 1, "one line cleared")
    eq(M._flash, "LINE CLEARED", "clear flash on locking key")
    eq(g.state.last_clear, 1, "stale field present for the tick phase below")
    -- stale-refire check: empty board, last_clear still 1, 50 live ticks
    M._flash = nil
    for y = 1, require("engine").ROWS do
        for x = 1, require("engine").WIDTH do g.state.board[y][x] = nil end
    end
    for _ = 1, 50 do mock.timers[1].cb() end
    eq(M._flash, nil, "no repaint from stale last_clear during repeated ticks")
    eq(g.state.last_clear, 1, "(last_clear indeed persisted, as documented)")
    -- second real clear is reported again, exactly once, on the tick that
    -- locks it (via gravity, not a key): arm clear, tick until lock.
    arm_bottom_clear(g)
    local n = 0
    while g.state.lines == 1 and n < 400 do mock.timers[1].cb(); n = n + 1 end
    eq(g.state.lines, 2, "gravity-tick lock cleared")
    eq(M._flash, "LINE CLEARED", "flash set by the clearing tick")
    M._flash = nil
    local y_at = n
    for _ = 1, 50 do mock.timers[1].cb() end
    eq(M._flash, nil, "not repainted on later ticks (from tick #" .. y_at .. ")")
end)

t("level-up reported once as LEVEL n; multi-line uses aggregate delta",
function()
    local M, mock = load_ui()
    mock.command_fn()
    local g, k = M._game, mock.on_key
    g.state.lines = 9
    arm_bottom_clear(g)
    k({ key = "Space", text = " " })
    eq(g.state.lines, 10)
    eq(g.state.level, 2, "engine leveled up")
    eq(M._flash, "LEVEL 2", "level-up takes the flash")
    -- aggregate: no further flash while counters are stable
    M._flash = nil
    for _ = 1, 40 do mock.timers[1].cb() end
    eq(M._flash, nil)
end)

t("restart resets counters without any stale line flash", function()
    local M, mock = load_ui()
    mock.command_fn()
    local g, k = M._game, mock.on_key
    arm_bottom_clear(g)
    k({ key = "Space", text = " " })
    eq(g.state.lines, 1)
    k({ text = "r" })
    k({ key = "Enter" })
    eq(M._flash, "restarted", "restart note wins")
    eq(g.state.lines, 0)
    M._flash = nil
    for _ = 1, 60 do mock.timers[1].cb() end
    eq(M._flash, nil, "no stale clear flash after restart")
end)

t("existing notes keep priority over clear deltas on the same press",
function()
    local M, mock = load_ui()
    mock.command_fn()
    local g, k = M._game, mock.on_key
    k({ text = "r" })                -- arm; hard drop cancels AND may clear
    arm_bottom_clear(g)
    k({ key = "Space", text = " " })
    eq(g.state.lines, 1, "clear happened on a cancel press")
    eq(M._flash, "restart cancelled", "restart-related note preserved")
    eq(M._await_restart, false)
end)

-- Render-geometry regression (user screenshot): live/locked/next blocks
-- collapsed to thin dashes and the ghost to dotted shade because glyph
-- rendering of U+2588/U+2591 depends on host font coverage; the last board
-- row also shared the frame's bottom border (old box height VISIBLE_ROWS+1
-- put the border on row 20, through the last playfield row). Cells are now
-- 2x1 space fills on colored backgrounds and the frame ends at row 21.
t("solid space fills only; frame encloses playfield; bottom row clear of border",
function()
    local engine = require("engine")
    local M, mock = load_ui()
    mock.command_fn()
    local g = M._game
    -- deterministic locked cells: full bottom row + one cell above it
    for x = 1, engine.WIDTH do g.state.board[engine.ROWS][x] = "I" end
    g.state.board[engine.ROWS - 1][1] = "O"
    M._flash = "LINE CLEARED"
    mock.drawn = {}
    M._draw()

    -- window geometry: frame rows 0..21, status row 22, window 0..22
    eq(M.ROWS, engine.VISIBLE_ROWS + 3, "window height covers status row")
    eq(M.FLASH_ROW, engine.VISIBLE_ROWS + 2, "status row sits below the frame")

    -- exactly one frame, bottom border on row 21 (not 20 = last playfield row)
    local box
    for _, d in ipairs(mock.drawn) do
        if d.op == "box" then
            truthy(not box, "exactly one frame per draw")
            box = d
        end
    end
    truthy(box, "frame drawn")
    eq(box[1], 1, "frame x")
    eq(box[2], 0, "frame y")
    eq(box[3], engine.WIDTH * 2 + 2, "frame width")
    eq(box[4], engine.VISIBLE_ROWS + 2, "frame height keeps border off row 20")
    eq(box[2] + box[4] - 1, 21, "bottom border row")

    -- occupancy + color: every locked cell has its exact 2x1 space fill
    local function filled(x, y, bg)
        local cx = 2 + (x - 1) * 2
        local cy = 1 + (y - engine.HIDDEN_ROWS - 1)
        for _, d in ipairs(mock.drawn) do
            if d.op == "fill" and d[1] == cx and d[2] == cy and d[3] == 2
                and d[4] == 1 and d[5] == " " and d[7] == bg then return true end
        end
        return false
    end
    for x = 1, engine.WIDTH do
        truthy(filled(x, engine.ROWS, 11), "bottom-row I cell painted on row 20")
    end
    truthy(filled(1, engine.ROWS - 1, 14), "row-21 O cell painted inside frame")

    -- no board-column cell fill ever touches border rows 0 or 21, and every
    -- fill is a space (background-painted): no block/shade glyphs anywhere
    for _, d in ipairs(mock.drawn) do
        if d.op == "fill" then
            eq(d[5], " ", "cell fills paint backgrounds, never glyphs")
            if d[3] == 2 and d[4] == 1 and d[1] >= 2
                and d[1] < 2 + engine.WIDTH * 2 then
                truthy(d[2] > 0 and d[2] < 21,
                    "board cell fill on border row " .. tostring(d[2]))
            end
        elseif d.op == "print" then
            local s = d[3]
            truthy(not s:find("\226\150\172") and not s:find("\226\150\145"),
                "no U+2588/U+2591 glyphs in printed text: " .. s)
        end
    end

    -- status flash prints on row 22, outside the frame entirely
    local flash_ok = false
    for _, d in ipairs(mock.drawn) do
        if d.op == "print" and d[2] == M.FLASH_ROW
            and d[3] == "LINE CLEARED" then flash_ok = true end
    end
    truthy(flash_ok, "flash on the status row below the bottom border")
end)

print(fails == 0 and "ALL UI TESTS PASSED" or (fails .. " FAILURES"))
os.exit(fails == 0 and 0 or 1)
