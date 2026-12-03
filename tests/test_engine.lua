-- tests/test_engine.lua — deterministic tests for engine.lua (slice 1).
-- Run from repo root: luajit tests/test_engine.lua
package.path = "./?.lua;" .. package.path
local engine = require("engine")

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
        error((msg and msg .. ": " or "") .. "expected " .. tostring(b) .. ", got " .. tostring(a), 2)
    end
end
local function truthy(a, msg)
    if not a then error(msg or "expected truthy", 2) end
end

local function sorted_cells(cells)
    local s = {}
    for _, c in ipairs(cells) do s[#s + 1] = c.x .. "," .. c.y end
    table.sort(s)
    return table.concat(s, " ")
end

local function collect_sequence(seed, n)
    local g = engine.new(seed)
    local names = { g.state.piece.name }
    while #names < n do names[#names + 1] = g:_spawn().name end
    return names
end

-- ---- shapes --------------------------------------------------------------

t("every rotation state has 4 distinct cells", function()
    for _, name in ipairs(engine.PIECE_NAMES) do
        for rot = 1, 4 do
            local seen = {}
            local cells = engine.cells(name, rot, 0, 0)
            eq(#cells, 4, name .. " rot" .. rot)
            for _, c in ipairs(cells) do
                truthy(not seen[c.x .. "," .. c.y], name .. " rot" .. rot .. " duplicate cell")
                seen[c.x .. "," .. c.y] = true
                truthy(c.x >= 0 and c.x <= 3 and c.y >= 0 and c.y <= 3, name .. " cell outside box")
            end
        end
    end
end)

t("cells() places absolute coords", function()
    eq(sorted_cells(engine.cells("T", 1, 4, 3)), "4,4 5,3 5,4 6,4")
end)

-- ---- seeded 7-bag ---------------------------------------------------------

t("same seed produces identical sequences", function()
    local a, b = collect_sequence(42, 14), collect_sequence(42, 14)
    eq(table.concat(a, ""), table.concat(b, ""), "diverged")
end)

t("different seeds produce different sequences", function()
    local a, b = collect_sequence(1, 14), collect_sequence(1234, 14)
    truthy(table.concat(a, "") ~= table.concat(b, ""), "sequences identical")
end)

t("7-bag: each consecutive group of 7 is all distinct", function()
    local names = collect_sequence(7, 700)
    local counts = {}
    for i, n in ipairs(names) do
        counts[n] = (counts[n] or 0) + 1
        local idx = (i - 1) % 7
        if idx > 0 then
            local g0 = i - idx -- bag start
            local seen = {}
            for k = g0, g0 + 6 do
                local v = names[k]
                truthy(not seen[v], "bag " .. g0 .. " duplicate " .. v)
                seen[v] = true
            end
        end
    end
    for _, p in ipairs(engine.PIECE_NAMES) do eq(counts[p], 100, "count " .. p) end
end)

-- ---- new game / spawn / collision / movement ------------------------------

t("new game state", function()
    local g = engine.new(1)
    truthy(g.state.piece, "piece spawned")
    eq(#g:cells(), 4)
    eq(#g.state.next, engine.NEXT_MIN)
    eq(g.state.over, false)
    eq(#g.board, engine.ROWS)
    eq(#g.board[1], 0) -- empty rows are sparse tables
end)

t("spawn keeps cells on the board, body on first visible row", function()
    for seed = 1, 10 do
        local g = engine.new(seed)
        local max_y = 0
        for _, c in ipairs(g:cells()) do
            truthy(c.x >= 1 and c.x <= engine.WIDTH, "x out of bounds seed " .. seed)
            truthy(c.y >= 1 and c.y <= engine.ROWS, "y out of bounds seed " .. seed)
            if c.y > max_y then max_y = c.y end
        end
        eq(max_y, engine.HIDDEN_ROWS + 1, "body row seed " .. seed)
    end
end)

t("move slides until wall, then refuses and does not move", function()
    for seed = 1, 10 do
        local g = engine.new(seed)
        local moved = 0
        while g:move(-1) do
            moved = moved + 1
            truthy(moved < 30, "never hit left wall")
        end
        local min_x = math.huge
        for _, c in ipairs(g:cells()) do min_x = math.min(min_x, c.x) end
        eq(min_x, 1, "left wall seed " .. seed)
        local x_before = g.state.piece.x
        eq(g:move(-1), false)
        eq(g.state.piece.x, x_before, "x changed on refused move")
        while g:move(1) do
            moved = moved + 1
            truthy(moved < 60, "never hit right wall")
        end
        local max_x = 0
        for _, c in ipairs(g:cells()) do max_x = math.max(max_x, c.x) end
        eq(max_x, engine.WIDTH, "right wall seed " .. seed)
    end
end)

t("move collides with locked cells", function()
    local g = engine.new(1)
    local p = g.state.piece
    -- wall off every column except the one under the piece body
    local body_x = nil
    for _, c in ipairs(g:cells()) do
        if c.y == engine.HIDDEN_ROWS + 1 then body_x = body_x or c.x end
    end
    for x = 1, engine.WIDTH do
        if x ~= body_x then g.board[engine.HIDDEN_ROWS + 1][x] = "X" end
    end
    eq(g:move(-1), false)
    eq(g:move(1), false)
    eq(g.state.piece.x, p.x, "moved despite collision")
end)

-- ---- rotation with kicks ---------------------------------------------------

t("rotate CW then CCW restores cells (open field)", function()
    local g = engine.new(1)
    local before = sorted_cells(g:cells())
    truthy(g:rotate(1))
    truthy(g:rotate(-1))
    eq(sorted_cells(g:cells()), before)
end)

t("four CW rotations return to original state, all pieces", function()
    for _, name in ipairs(engine.PIECE_NAMES) do
        local g = engine.new(1)
        g.state.piece.name = name
        g.state.piece.x, g.state.piece.y, g.state.piece.rot = 5, 8, 1
        local before = sorted_cells(g:cells())
        for _ = 1, 4 do truthy(g:rotate(1), name .. " rotate failed") end
        eq(g.state.piece.rot, 1, name .. " rot not back to spawn")
        eq(sorted_cells(g:cells()), before, name .. " not identity")
    end
end)

t("wall kick shifts piece away from wall on rotate", function()
    local g = engine.new(1)
    g.state.piece = { name = "T", x = 0, y = 5, rot = 1 } -- white-box: flush into left wall
    eq(g:collides(g.state.piece), true, "setup should collide")
    truthy(g:rotate(-1), "kicked rotate should succeed")
    eq(g.state.piece.rot, 4)
    eq(g.state.piece.x, 1, "kick should shift +1 off the wall")
    eq(g:collides(g.state.piece), false)
end)

t("rotate refuses when every kick position collides", function()
    local g = engine.new(1)
    g.state.piece = { name = "T", x = 5, y = 10, rot = 1 }
    -- solid block around the piece in all five kick regions
    for y = 8, 13 do
        for x = 2, 9 do
            g.board[y][x] = nil
        end
    end
    for y = 8, 12 do
        for x = 2, 9 do
            if not (y == 10 and x >= 4 and x <= 6) and not (y == 11 and x == 5) then
                g.board[y][x] = "X"
            end
        end
    end
    g.board[9][5] = "X" g.board[9][4] = "X" g.board[9][6] = "X"
    local before = { g.state.piece.rot, g.state.piece.x, g.state.piece.y }
    eq(g:rotate(1), false)
    eq(g.state.piece.rot, before[1], "rot changed on failed rotate")
    eq(g.state.piece.x, before[2], "x changed on failed rotate")
    eq(g.state.piece.y, before[3], "y changed on failed rotate")
end)

-- ---- state guards -----------------------------------------------------------

t("paused and over states refuse input", function()
    local g = engine.new(1)
    g.state.paused = true
    eq(g:move(1), false)
    eq(g:rotate(1), false)
    g.state.paused = false
    eq(g:move(1), true)
    g.state.over = true
    eq(g:move(-1), false)
    eq(g:rotate(-1), false)
end)

-- ---- next queue --------------------------------------------------------------

t("next queue stays filled and matches seeded sequence", function()
    local g = engine.new(99)
    eq(#g.state.next, engine.NEXT_MIN)
    local seen = { g.state.piece.name }
    for _ = 1, 12 do
        g:_spawn()
        seen[#seen + 1] = g.state.piece.name
        truthy(#g.state.next >= engine.NEXT_MIN, "queue drained")
    end
    eq(table.concat(seen, ""), table.concat(collect_sequence(99, 13), ""))
end)

-- ---- slice 2: gravity, drops, lock delay, clears, level, top out ----------

t("gravity_interval shape and clamps", function()
    eq(engine.gravity_interval(1), 1)
    truthy(engine.gravity_interval(5) < engine.gravity_interval(1), "L5 not faster")
    truthy(engine.gravity_interval(10) < engine.gravity_interval(5), "L10 not faster")
    eq(engine.gravity_interval(100), engine.gravity_interval(20), "no upper clamp")
    eq(engine.gravity_interval(0), engine.gravity_interval(1), "no lower clamp")
end)

t("tick applies gravity per interval with carry-over", function()
    local g = engine.new(1)
    local y0 = g.state.piece.y
    g:tick(engine.gravity_interval(1) * 0.5)
    eq(g.state.piece.y, y0, "fell too early")
    g:tick(engine.gravity_interval(1) * 0.5)
    eq(g.state.piece.y, y0 + 1, "did not fall after full interval")
    g:tick(engine.gravity_interval(1) * 2.5)
    eq(g.state.piece.y, y0 + 3, "multi-row tick")
    g.state.paused = true
    g:tick(100)
    eq(g.state.piece.y, y0 + 3, "tick while paused")
end)

t("soft drop falls one row and scores", function()
    local g = engine.new(1)
    local y0, s0 = g.state.piece.y, g.state.score
    eq(g:soft_drop(), true)
    eq(g.state.piece.y, y0 + 1)
    eq(g.state.score, s0 + engine.SOFT_DROP_SCORE)
    while g:soft_drop() do end
    eq(g:soft_drop(), false, "still falling at rest")
end)

t("hard drop lands on floor, scores, locks, spawns next", function()
    local g = engine.new(1)
    local p = g.state.piece
    local s0 = g.state.score
    local dist = g:hard_drop()
    truthy(dist > 0, "no drop distance")
    local lowest = 0
    for y = engine.ROWS, 1, -1 do
        for x = 1, engine.WIDTH do
            if g.board[y][x] then lowest = y break end
        end
        if lowest > 0 then break end
    end
    eq(lowest, engine.ROWS, "locked cells should touch the floor")
    eq(g.state.score, s0 + engine.HARD_DROP_SCORE * dist)
    truthy(g.state.piece ~= nil and g.state.piece ~= p, "next piece not spawned")
    eq(g.state.over, false)
end)

t("lock delay: grounded piece locks LOCK_DELAY after landing", function()
    local g = engine.new(1)
    g.state.piece = { name = "O", x = 4, y = engine.ROWS - 1, rot = 1 }
    local p = g.state.piece
    g:tick(engine.LOCK_DELAY * 0.99)
    eq(g.state.piece, p, "locked too early")
    g:tick(engine.LOCK_DELAY * 0.02)
    truthy(g.state.piece ~= p, "did not lock after delay")
    eq(g.board[engine.ROWS][5], "O", "O not frozen into board")
    eq(g.state.resets, 0)
end)

t("lock delay move-reset works and is capped at MAX_RESETS", function()
    local g = engine.new(1)
    g.state.piece = { name = "O", x = 4, y = engine.ROWS - 1, rot = 1 }
    local p = g.state.piece
    for i = 1, engine.MAX_RESETS do
        g:tick(engine.LOCK_DELAY * 0.99) -- almost due...
        eq(g:move(i % 2 == 0 and 1 or -1), true, "move " .. i .. " refused")
        eq(g.state.resets, i)
        eq(g.state.lock_timer, 0, "timer not reset at cap-1")
    end
    g:tick(engine.LOCK_DELAY * 0.99)
    eq(g.state.piece, p, "died despite resets")
    eq(g:move(1), true) -- cap reached: allowed, but must NOT reset the timer
    eq(g.state.resets, engine.MAX_RESETS)
    truthy(g.state.lock_timer > 0, "timer was reset past the cap")
    g:tick(engine.LOCK_DELAY * 0.02)
    truthy(g.state.piece ~= p, "did not lock at cap when timer expired")
end)

t("single clear scores, rows above fall down", function()
    local g = engine.new(1)
    for x = 3, engine.WIDTH do g.board[engine.ROWS][x] = "X" end
    g.state.piece = { name = "O", x = 0, y = 5, rot = 1 }
    local dist = g:hard_drop()
    eq(dist, 16, "unexpected drop distance")
    eq(g.state.last_clear, 1)
    eq(g.state.lines, 1)
    eq(g.state.score, engine.HARD_DROP_SCORE * dist + engine.SCORE_TABLE[1] * 1)
    eq(g.board[engine.ROWS][1], "O", "O pair should have fallen into cleared row")
    eq(g.board[engine.ROWS][2], "O")
    eq(g.board[engine.ROWS][3], nil, "X row should be gone")
end)

t("tetris scores 800 at level 1 and clears four rows", function()
    local g = engine.new(1)
    for y = 19, 22 do
        for x = 2, engine.WIDTH do g.board[y][x] = "X" end
    end
    g.state.piece = { name = "I", x = -1, y = 5, rot = 2 } -- vertical in col 1
    local dist = g:hard_drop()
    eq(g.state.last_clear, 4)
    eq(g.state.lines, 4)
    eq(g.state.level, 1)
    eq(g.state.score, engine.HARD_DROP_SCORE * dist + engine.SCORE_TABLE[4] * 1)
    for y = 19, 22 do
        for x = 1, engine.WIDTH do
            eq(g.board[y][x], nil, "row " .. y .. " col " .. x .. " should be empty")
        end
    end
end)

t("clear is scored at the current level, level rises every 10 lines", function()
    local g = engine.new(1)
    g.state.lines, g.state.level = 9, 1
    for x = 3, engine.WIDTH do g.board[engine.ROWS][x] = "X" end
    g.state.piece = { name = "O", x = 0, y = 5, rot = 1 }
    local s0 = g.state.score
    local dist = g:hard_drop()
    eq(g.state.lines, 10)
    eq(g.state.level, 2, "level should rise after 10 lines")
    eq(g.state.score, s0 + engine.HARD_DROP_SCORE * dist + engine.SCORE_TABLE[1] * 1,
       "clear must be scored at the pre-clear level")
end)

t("top out ends the game and rejects input", function()
    local g = engine.new(1)
    local guard = 0
    while not g.state.over and guard < 500 do
        g:hard_drop()
        guard = guard + 1
    end
    eq(g.state.over, true, "no top out in 500 hard drops")
    eq(g:hard_drop(), 0)
    eq(g:soft_drop(), false)
    eq(g:move(1), false)
    eq(g:rotate(1), false)
    local y = g.state.piece and g.state.piece.y or nil
    g:tick(100)
    eq(g.state.piece and g.state.piece.y or nil, y, "tick moved a dead game")
end)

-- ---- slice 3: canonical SRS kicks, hold, ghost, pause, restart -------------

t("O rotation is invariant in every state", function()
    local g = engine.new(1)
    g.state.piece = { name = "O", x = 4, y = 8, rot = 1 }
    local before = sorted_cells(g:cells())
    for _ = 1, 4 do
        truthy(g:rotate(1))
        eq(sorted_cells(g:cells()), before, "O cells moved")
    end
    for _ = 1, 4 do
        truthy(g:rotate(-1))
        eq(sorted_cells(g:cells()), before, "O cells moved (CCW)")
    end
    eq(g.state.piece.x, 4)
    eq(g.state.piece.y, 8)
end)

t("open field: every piece rotates freely in every state and direction", function()
    for _, name in ipairs(engine.PIECE_NAMES) do
        for y = 5, 14 do
            for x = 3, 6 do
                for _, dir in ipairs({ 1, -1 }) do
                    local g = engine.new(1)
                    g.state.piece = { name = name, x = x, y = y, rot = 1 }
                    for _ = 1, 8 do
                        truthy(g:rotate(dir),
                               name .. " @" .. x .. "," .. y .. " dir" .. dir)
                    end
                end
            end
        end
    end
end)

t("canonical I kicks: right wall rejects test 1, stack forces deep test 4", function()
    -- vertical I in col 10, mid-air: test 1 (0,0) off-wall, test 2 shifts left
    local g = engine.new(1)
    g.state.piece = { name = "I", x = 8, y = 19, rot = 2 }
    eq(g:collides(g.state.piece), false, "setup must be valid")
    truthy(g:rotate(1))
    eq(g.state.piece.rot, 3)
    eq(g.state.piece.x, 7)
    eq(g.state.piece.y, 19)
    eq(sorted_cells(g:cells()), sorted_cells(engine.cells("I", 3, 7, 19)))
    -- same, but a wall of blocks at row 21 cols 7..9 pushes the kick up two
    local g2 = engine.new(1)
    g2.state.piece = { name = "I", x = 8, y = 19, rot = 2 }
    for x = 7, 9 do g2.board[21][x] = "X" end
    eq(g2:collides(g2.state.piece), false, "setup 2 must be valid")
    truthy(g2:rotate(1), "deep kick should still succeed")
    eq(g2.state.piece.rot, 3)
    eq(g2.state.piece.x, 7, "deep kick x")
    eq(g2.state.piece.y, 17, "deep kick should lift two rows (dz=+2)")
    eq(sorted_cells(g2:cells()), sorted_cells(engine.cells("I", 3, 7, 17)))
    eq(g2:collides(g2.state.piece), false)
end)

t("canonical T kick: floor+stack forces the two-row floor kick (test 4)", function()
    local g = engine.new(1)
    g.state.piece = { name = "T", x = 4, y = 20, rot = 4 } -- nub down, on floor
    g.board[21][6] = "X" -- blocks test 1 (nub-up landing)
    g.board[21][3] = "X" -- blocks test 2 (shift left)
    g.board[22][3] = "X" -- blocks test 3 (shift left, drop)
    eq(g:collides(g.state.piece), false, "setup must be valid")
    truthy(g:rotate(1))
    eq(g.state.piece.rot, 1)
    eq(g.state.piece.x, 4)
    eq(g.state.piece.y, 18, "should kick two rows up")
    eq(sorted_cells(g:cells()), "4,19 5,18 5,19 6,19")
end)

t("hold swaps once per piece, refills on natural spawn, consumes no next", function()
    local g = engine.new(1)
    local n1 = g.state.piece.name
    local next_before = table.concat(g.state.next, "")
    eq(g:hold(), true)
    eq(g.state.held, n1)
    eq(g.state.piece.name, next_before:sub(1, 1))
    eq(g.state.can_hold, false)
    eq(g:hold(), false, "second hold before lock allowed")
    eq(g.state.held, n1, "refused hold changed held")
    eq(#g.state.next, engine.NEXT_MIN, "queue must stay topped up after hold")
    eq(table.concat(g.state.next, ""):sub(1, engine.NEXT_MIN - 1), next_before:sub(2),
       "hold must shift next by one")
    g:hard_drop() -- natural spawn re-arms hold
    eq(g.state.can_hold, true)
    local n2 = g.state.piece.name
    eq(g:hold(), true)
    eq(g.state.held, n2, "held should now be the second piece")
    eq(g.state.piece.name, n1, "first held piece should come back")
end)

t("hold into blocked spawn tops out", function()
    local g = engine.new(1)
    for y = 2, 3 do
        for x = 1, engine.WIDTH do g.board[y][x] = "X" end
    end
    eq(g.state.over, false)
    eq(g:hold(), true)
    eq(g.state.over, true, "hold into ceiling must end the game")
    eq(g.state.piece.y, engine.HIDDEN_ROWS) -- dead piece still reported
end)

t("ghost lands on floor and freezes on top of a stack", function()
    local g = engine.new(1)
    g.state.piece = { name = "T", x = 3, y = 2, rot = 1 }
    local gh = g:ghost_cells()
    eq(#gh, 4)
    local lowest = 0
    for _, c in ipairs(gh) do
        lowest = math.max(lowest, c.y)
        eq(c.x >= 1 and c.x <= engine.WIDTH, true, "ghost x off board")
    end
    eq(lowest, engine.ROWS, "ghost should rest on the floor")
    g.board[15][4] = "X" -- directly under the nub column
    gh = g:ghost_cells()
    eq(sorted_cells(gh), "3,14 4,13 4,14 5,14")
    eq(g.state.piece.y, 2, "ghost_cells must not move the piece")
    g.state.over = true
    eq(#g:ghost_cells(), 0, "ghost when dead")
end)

t("pause toggles and gates all gameplay input; ignored after game over", function()
    local g = engine.new(1)
    eq(g:toggle_pause(), true)
    local y = g.state.piece.y
    g:tick(10)
    eq(g.state.piece.y, y, "gravity ran while paused")
    eq(g:move(1), false)
    eq(g:rotate(1), false)
    eq(g:soft_drop(), false)
    eq(g:hard_drop(), 0)
    eq(g:hold(), false)
    eq(g:toggle_pause(), false)
    g:tick(engine.gravity_interval(1))
    truthy(g.state.piece.y > y or g.state.over, "gravity still dead after resume")
    g.state.over = true
    eq(g:toggle_pause(), false, "pause toggled after game over")
end)

t("restart reuses original seed, explicit seed overrides, state is wiped", function()
    local g = engine.new(3)
    local fresh = engine.new(3)
    local state_ref = g.state
    while not g.state.over do g:hard_drop() end
    g:restart()
    truthy(g.state == state_ref, "restart must keep the state table")
    eq(g.state.over, false)
    eq(g.state.paused, false)
    eq(g.state.held, nil)
    eq(g.state.can_hold, true)
    eq(g.state.score, 0)
    eq(g.state.lines, 0)
    eq(g.state.level, 1)
    eq(g.state.piece.name, fresh.state.piece.name)
    eq(table.concat(g.state.next, ""), table.concat(fresh.state.next, ""))
    for y = 1, engine.ROWS do -- board wiped
        for x = 1, engine.WIDTH do eq(g.board[y][x], nil, "board row " .. y) end
    end
    local other = engine.new(77)
    g:restart(77)
    eq(g.state.piece.name, other.state.piece.name)
    eq(g.state.seed, 77)
    g:restart() -- keeps the NEW seed afterwards
    eq(table.concat(g.state.next, ""), table.concat(other.state.next, ""))
end)

t("game over via blocked spawn; buffer above the ceiling collides", function()
    local g = engine.new(1)
    for y = 2, 3 do
        for x = 1, engine.WIDTH - 1 do g.board[y][x] = "X" end -- col 10 open: not a full row
    end
    g.state.piece = { name = "O", x = 0, y = 10, rot = 1 } -- reachable air, empty there
    g:hard_drop()
    eq(g.state.last_clear, 0)
    eq(g.state.over, true, "spawn into blocked rows must top out")
    eq(g:soft_drop(), false)
    -- hidden buffer is bounded: a cell above row 1 is a collision ...
    local g2 = engine.new(2)
    g2.state.piece = { name = "T", x = 4, y = 0, rot = 1 } -- nub at y=0
    eq(g2:collides(g2.state.piece), true, "cell above buffer must collide")
    eq(g2:move(1), false, "moved-to position is still above the buffer")
    g2.state.piece.y = 1 -- all cells within the buffer now
    eq(g2:collides(g2.state.piece), false)
    eq(g2:move(1), true)
    eq(g2.state.piece.x, 5)
    -- ... and locking such a piece is a defensive top out
    local g3 = engine.new(2)
    g3.state.piece = { name = "T", x = 4, y = 0, rot = 1 }
    g3:_lock()
    eq(g3.state.over, true, "locking above the ceiling must top out")
    eq(g3.state.piece, nil)
end)

-- -----------------------------------------------------------------------------

if fails > 0 then
    print(("\n%d test(s) FAILED"):format(fails))
    os.exit(1)
end
print("\nall tests passed")
