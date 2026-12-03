-- engine.lua — Pyro TUI Tetris rules engine (pure Lua 5.3+/LuaJIT, no UI, no deps).
-- Slice 1: seeded 7-bag, 10x20 visible board + 2 hidden spawn rows,
-- shape rotation-state offsets, spawn, collision, lateral movement,
-- rotation with simplified SRS-style kicks. API docs: ENGINE.md.
-- Original implementation (c) Pyro TUI Tetris contributors.

local engine = {}

engine.WIDTH = 10
engine.VISIBLE_ROWS = 20
engine.HIDDEN_ROWS = 2
engine.ROWS = engine.VISIBLE_ROWS + engine.HIDDEN_ROWS -- 22; y=1..2 hidden spawn room
engine.NEXT_MIN = 5

engine.PIECE_NAMES = { "I", "J", "L", "O", "S", "T", "Z" }

-- Cells per rotation state {1=spawn, 2=CW, 3=180, 4=CCW}, offsets relative to the
-- bounding box top-left: {x=box_x, y=box_y}. Boxes: 3 wide for J L S T Z O, 4 for I.
-- y increases downward, x increases rightward.
local SHAPES = {
    I = {
        { {x=0,y=1}, {x=1,y=1}, {x=2,y=1}, {x=3,y=1} },
        { {x=2,y=0}, {x=2,y=1}, {x=2,y=2}, {x=2,y=3} },
        { {x=0,y=2}, {x=1,y=2}, {x=2,y=2}, {x=3,y=2} },
        { {x=1,y=0}, {x=1,y=1}, {x=1,y=2}, {x=1,y=3} },
    },
    J = {
        { {x=0,y=0}, {x=0,y=1}, {x=1,y=1}, {x=2,y=1} },
        { {x=1,y=0}, {x=2,y=0}, {x=1,y=1}, {x=1,y=2} },
        { {x=0,y=1}, {x=1,y=1}, {x=2,y=1}, {x=2,y=2} },
        { {x=1,y=0}, {x=1,y=1}, {x=0,y=2}, {x=1,y=2} },
    },
    L = {
        { {x=2,y=0}, {x=0,y=1}, {x=1,y=1}, {x=2,y=1} },
        { {x=1,y=0}, {x=1,y=1}, {x=1,y=2}, {x=2,y=2} },
        { {x=0,y=1}, {x=1,y=1}, {x=2,y=1}, {x=0,y=2} },
        { {x=0,y=0}, {x=1,y=0}, {x=1,y=1}, {x=1,y=2} },
    },
    O = {
        { {x=1,y=0}, {x=2,y=0}, {x=1,y=1}, {x=2,y=1} },
        { {x=1,y=0}, {x=2,y=0}, {x=1,y=1}, {x=2,y=1} },
        { {x=1,y=0}, {x=2,y=0}, {x=1,y=1}, {x=2,y=1} },
        { {x=1,y=0}, {x=2,y=0}, {x=1,y=1}, {x=2,y=1} },
    },
    S = {
        { {x=1,y=0}, {x=2,y=0}, {x=0,y=1}, {x=1,y=1} },
        { {x=1,y=0}, {x=1,y=1}, {x=2,y=1}, {x=2,y=2} },
        { {x=1,y=1}, {x=2,y=1}, {x=0,y=2}, {x=1,y=2} },
        { {x=0,y=0}, {x=0,y=1}, {x=1,y=1}, {x=1,y=2} },
    },
    T = {
        { {x=1,y=0}, {x=0,y=1}, {x=1,y=1}, {x=2,y=1} },
        { {x=1,y=0}, {x=1,y=1}, {x=2,y=1}, {x=1,y=2} },
        { {x=0,y=1}, {x=1,y=1}, {x=2,y=1}, {x=1,y=2} },
        { {x=1,y=0}, {x=0,y=1}, {x=1,y=1}, {x=1,y=2} },
    },
    Z = {
        { {x=0,y=0}, {x=1,y=0}, {x=1,y=1}, {x=2,y=1} },
        { {x=2,y=0}, {x=1,y=1}, {x=2,y=1}, {x=1,y=2} },
        { {x=0,y=1}, {x=1,y=1}, {x=1,y=2}, {x=2,y=2} },
        { {x=1,y=0}, {x=0,y=1}, {x=1,y=1}, {x=0,y=2} },
    },
}
engine.SHAPES = SHAPES

-- Canonical SRS wall-kick tables, per transition. Keys "from>to" with states
-- 1=spawn(0), 2=CW(R), 3=180(2), 4=CCW(L). Offsets {dx, dz}, dz positive UP
-- (board y is applied as y - dz). JLSTZ and I use the Tetris Guideline tables;
-- O is invariant (identical cells in every state, only the (0,0) test applies).
local KICKS_JLSTZ = {
    ["1>2"] = { {0,0}, {-1,0}, {-1, 1}, {0,-2}, {-1,-2} }, -- 0->R
    ["2>1"] = { {0,0}, { 1,0}, { 1,-1}, {0, 2}, { 1, 2} }, -- R->0
    ["2>3"] = { {0,0}, { 1,0}, { 1,-1}, {0, 2}, { 1, 2} }, -- R->2
    ["3>2"] = { {0,0}, {-1,0}, {-1, 1}, {0,-2}, {-1,-2} }, -- 2->R
    ["3>4"] = { {0,0}, { 1,0}, { 1, 1}, {0,-2}, { 1,-2} }, -- 2->L
    ["4>3"] = { {0,0}, {-1,0}, {-1,-1}, {0, 2}, {-1, 2} }, -- L->2
    ["4>1"] = { {0,0}, {-1,0}, {-1,-1}, {0, 2}, {-1, 2} }, -- L->0
    ["1>4"] = { {0,0}, { 1,0}, { 1, 1}, {0,-2}, { 1,-2} }, -- 0->L
}
local KICKS_I = {
    ["1>2"] = { {0,0}, {-2,0}, { 1,0}, {-2,-1}, { 1, 2} }, -- 0->R
    ["2>1"] = { {0,0}, { 2,0}, {-1,0}, { 2, 1}, {-1,-2} }, -- R->0
    ["2>3"] = { {0,0}, {-1,0}, { 2,0}, {-1, 2}, { 2,-1} }, -- R->2
    ["3>2"] = { {0,0}, { 1,0}, {-2,0}, { 1,-2}, {-2, 1} }, -- 2->R
    ["3>4"] = { {0,0}, { 2,0}, {-1,0}, { 2, 1}, {-1,-2} }, -- 2->L
    ["4>3"] = { {0,0}, {-2,0}, { 1,0}, {-2,-1}, { 1, 2} }, -- L->2
    ["4>1"] = { {0,0}, { 1,0}, {-2,0}, { 1,-2}, {-2, 1} }, -- L->0
    ["1>4"] = { {0,0}, {-1,0}, { 2,0}, {-1, 2}, { 2,-1} }, -- 0->L
}
local KICKS_O = { [""] = { {0,0} } }
engine.KICKS_JLSTZ = KICKS_JLSTZ
engine.KICKS_I = KICKS_I

local function kicks_for(name, from, to)
    local key = from .. ">" .. to
    if name == "I" then return KICKS_I[key] or KICKS_O[""] end
    if name == "O" then return KICKS_O[""] end
    return KICKS_JLSTZ[key] or KICKS_O[""]
end

-- Deterministic per-instance RNG: xorshift32 in pure Lua 5.1-compatible
-- arithmetic (no bit-op syntax; works on LuaJIT 5.1 builds and Lua 5.3+).
local M32 = 4294967296 -- 2^32
local function shr32(x, n) return math.floor(x / 2^n) end
local function shl32(x, n) return (x * 2^n) % M32 end
local function xor32(a, b)
    local r, m = 0, 1
    while a > 0 or b > 0 do
        local av, bv = a % 2, b % 2
        if av ~= bv then r = r + m end
        a, b, m = (a - av) / 2, (b - bv) / 2, m * 2
    end
    return r
end

local Rng = {}
Rng.__index = Rng

local function rng_new(seed)
    local s = math.floor(seed or 1) % M32
    if s < 0 then s = s + M32 end
    if s == 0 then s = 2654435769 end -- 0x9E3779B9; xorshift needs nonzero state
    return setmetatable({ s = s }, Rng)
end

function Rng:u32()
    local s = self.s
    s = xor32(s, shl32(s, 13))
    s = xor32(s, shr32(s, 17))
    s = xor32(s, shl32(s, 5))
    self.s = s
    return s
end

function Rng:range(n) return self:u32() % n end

-- Fisher-Yates shuffle of the 7 tetrominoes: one complete bag per call.
function Rng:next_bag()
    local bag = {}
    for i = 1, 7 do bag[i] = engine.PIECE_NAMES[i] end
    for i = 7, 2, -1 do
        local j = self:range(i) + 1
        bag[i], bag[j] = bag[j], bag[i]
    end
    return bag
end

engine.rng_new = rng_new

local Game = {}
Game.__index = Game
engine.Game = Game

-- Absolute board cells for a piece kind in a given state/position. Pure helper.
function engine.cells(name, rot, x, y)
    local state = SHAPES[name][rot]
    local out = {}
    for _, c in ipairs(state) do
        out[#out + 1] = { x = x + c.x, y = y + c.y }
    end
    return out
end

-- Deterministic constructor: same seed => identical piece sequence.
function engine.new(seed)
    local self = setmetatable({}, Game)
    self.rng = rng_new(seed or 1)
    self.board = {} -- board[y][x]: nil = empty, string = locked piece kind
    for y = 1, engine.ROWS do self.board[y] = {} end
    self.bag = {}
    self.state = {
        board = self.board, -- live reference (UI may render it directly)
        piece = nil,        -- { name=, x=, y=, rot=1..4 } or nil when over
        next = {},          -- upcoming piece names, #next >= engine.NEXT_MIN
        over = false,
        paused = false,
        held = nil,
        can_hold = true,
        seed = seed or 1,
        score = 0,
        lines = 0,
        level = 1,
        last_clear = 0,     -- lines cleared by the most recent lock
        drop_timer = 0,     -- seconds since piece spawn / last gravity step
        lock_timer = 0,     -- seconds current piece has been grounded
        resets = 0,         -- lock-delay resets used by current piece
    }
    self:_spawn()
    return self
end

function Game:_refill_next()
    if #self.bag == 0 then self.bag = self.rng:next_bag() end
    local s = self.state
    s.next[#s.next + 1] = table.remove(self.bag, 1)
end

-- Take next[1] (after topping the queue up), spawn it, top out on collision.
-- Optional name spawns that piece directly (hold swap) without popping next.
function Game:_spawn(name)
    local s = self.state
    if not name then
        while #s.next < engine.NEXT_MIN + 1 do self:_refill_next() end
        name = table.remove(s.next, 1)
    end
    local piece = {
        name = name,
        x = (name == "O") and 4 or 3, -- 1-based board col of box left edge
        y = engine.HIDDEN_ROWS,     -- body row lands on first visible row (y=3)
        rot = 1,
    }
    s.piece = piece
    if self:collides(piece) then s.over = true end
    s.drop_timer, s.lock_timer, s.resets = 0, 0, 0
    return piece
end

function Game:cells(piece)
    piece = piece or self.state.piece
    if not piece then return {} end
    return engine.cells(piece.name, piece.rot, piece.x, piece.y)
end

function Game:collides(piece)
    for _, c in ipairs(self:cells(piece)) do
        -- cells above the 2-row hidden buffer count as collisions
        if c.y < 1 or c.x < 1 or c.x > engine.WIDTH or c.y > engine.ROWS then return true end
        if self.board[c.y][c.x] then return true end
    end
    return false
end

function Game:_active()
    return self.state.piece ~= nil and not self.state.over and not self.state.paused
end

-- Shift current piece by dx columns. Returns true if the move happened.
function Game:move(dx)
    if not self:_active() then return false end
    local p = self.state.piece
    local old = p.x
    p.x = old + dx
    if self:collides(p) then
        p.x = old
        return false
    end
    self:_reset_lock()
    return true
end

-- Rotate CW (dir=1) or CCW (dir=-1) with canonical SRS kicks. True on success;
-- state is fully restored when every kick position collides.
function Game:rotate(dir)
    if not self:_active() then return false end
    local p = self.state.piece
    dir = (dir ~= nil and dir < 0) and -1 or 1
    local old_rot, old_x, old_y = p.rot, p.x, p.y
    local new_rot = ((p.rot - 1 + dir) % 4) + 1
    local kicks = kicks_for(p.name, old_rot, new_rot)
    p.rot = new_rot
    for _, k in ipairs(kicks) do
        p.x = old_x + k[1]
        p.y = old_y - k[2]
        if not self:collides(p) then
            self:_reset_lock()
            return true
        end
    end
    p.rot, p.x, p.y = old_rot, old_x, old_y
    return false
end

-- ---- gravity, drops, lock delay, line clears (slice 2) ---------------------

engine.LOCK_DELAY = 0.5   -- seconds a grounded piece may survive with resets
engine.MAX_RESETS = 15    -- cap: after this many grounded move/rotate resets,
                          -- the lock timer is no longer restarted
engine.SOFT_DROP_SCORE = 1 -- per cell
engine.HARD_DROP_SCORE = 2 -- per cell
engine.SCORE_TABLE = { [0] = 0, 100, 300, 500, 800 } -- index = lines cleared

-- Seconds per row of natural gravity, level 1..20 (cap keeps it playable).
function engine.gravity_interval(level)
    if level < 1 then level = 1 end
    if level > 20 then level = 20 end
    return math.max(0.02, (0.8 - (level - 1) * 0.007) ^ (level - 1))
end

function Game:_can_fall()
    local p = self.state.piece
    p.y = p.y + 1
    local hit = self:collides(p)
    p.y = p.y - 1
    return not hit
end

-- Grounded move-reset for the lock delay, bounded by MAX_RESETS. Once the cap
-- is reached the timer keeps running, so the piece locks on its original
-- schedule no matter how much the player jiggles it.
function Game:_reset_lock()
    local s = self.state
    if not s.piece or s.over or self:_can_fall() then return end
    if s.resets < engine.MAX_RESETS then
        s.lock_timer = 0
        s.resets = s.resets + 1
    end
end

-- Advance gravity and lock delay by dt seconds. Deterministic: same dt
-- sequence => same result.
function Game:tick(dt)
    if not self:_active() then return end
    local s = self.state
    local p = s.piece
    if self:_can_fall() then
        s.drop_timer = s.drop_timer + dt
        local interval = engine.gravity_interval(s.level)
        while s.drop_timer >= interval and self:_can_fall() do
            s.drop_timer = s.drop_timer - interval
            p.y = p.y + 1
            s.lock_timer = 0 -- landed on a new row: fresh lock window
        end
    else
        s.lock_timer = s.lock_timer + dt
        if s.lock_timer >= engine.LOCK_DELAY then self:_lock() end
    end
end

-- One soft-drop row: +SOFT_DROP_SCORE, resets gravity timer. False when the
-- piece cannot fall (lock delay then runs via tick).
function Game:soft_drop()
    if not self:_active() then return false end
    if not self:_can_fall() then return false end
    self.state.piece.y = self.state.piece.y + 1
    self.state.score = self.state.score + engine.SOFT_DROP_SCORE
    self.state.drop_timer = 0
    return true
end

-- Drop to the resting position (+HARD_DROP_SCORE per cell), lock immediately.
-- Returns the number of cells dropped.
function Game:hard_drop()
    if not self:_active() then return 0 end
    local p = self.state.piece
    local dist = 0
    while self:_can_fall() do
        p.y = p.y + 1
        dist = dist + 1
    end
    self.state.score = self.state.score + engine.HARD_DROP_SCORE * dist
    self:_lock()
    return dist
end

-- Remove full rows (cells above fall down). Returns lines cleared.
function Game:_clear_lines()
    local s = self.state
    local kept, cleared = {}, 0
    for y = 1, engine.ROWS do
        local full = true
        for x = 1, engine.WIDTH do
            if not s.board[y][x] then full = false break end
        end
        if full then cleared = cleared + 1 else kept[#kept + 1] = y end
    end
    if cleared > 0 then
        local nb = {}
        for y = 1, engine.ROWS do nb[y] = {} end
        local base = engine.ROWS - #kept
        for i, y in ipairs(kept) do nb[base + i] = s.board[y] end
        self.board = nb
        s.board = nb
    end
    return cleared
end

-- Freeze piece into the board, clear lines, score, level up, spawn next.
-- Locking any cell above the board or spawning into a block sets state.over.
function Game:_lock()
    local s = self.state
    local p = s.piece
    for _, c in ipairs(self:cells(p)) do
        if c.y < 1 then
            s.over = true -- locked above the visible ceiling: top out
        else
            s.board[c.y][c.x] = p.name
        end
    end
    s.piece = nil
    local cleared = self:_clear_lines()
    s.last_clear = cleared
    if cleared > 0 then
        s.score = s.score + engine.SCORE_TABLE[cleared] * s.level
        s.lines = s.lines + cleared
        s.level = math.floor(s.lines / 10) + 1
    end
    if not s.over then
        self:_spawn()
        s.can_hold = true -- natural spawn re-arms the once-per-piece hold
    end
    return cleared
end

-- Swap current piece with the hold slot; one swap per piece until the next
-- natural lock. held=nil acts like a free first hold. Returns false when
-- refused (not active, or hold already used). Spawn collision => state.over.
function Game:hold()
    if not self:_active() or not self.state.can_hold then return false end
    local s = self.state
    local prev = s.held
    s.held = s.piece.name
    s.can_hold = false
    self:_spawn(prev)
    return true
end

-- Absolute cells where the piece would land from its current x/rot (ghost
-- piece outline for the UI). Current cells when already at rest; {} when dead.
function Game:ghost_cells()
    if not self:_active() then return {}
    end
    local p = self.state.piece
    local oy = p.y
    repeat p.y = p.y + 1 until self:collides(p)
    p.y = p.y - 1
    local cells = self:cells(p)
    p.y = oy
    return cells
end

-- Flip the pause flag (blocks tick/move/rotate/drops/hold). Ignored after
-- game over. Returns the resulting paused state.
function Game:toggle_pause()
    local s = self.state
    if s.over then return s.paused end
    s.paused = not s.paused
    return s.paused
end

-- Fresh game on this instance, keeping the state table identity (UI may hold
-- references). seed defaults to the game's original seed.
function Game:restart(seed)
    if seed == nil then seed = self.state.seed end
    self.rng = rng_new(seed)
    self.board = {}
    for y = 1, engine.ROWS do self.board[y] = {} end
    self.bag = {}
    local s = self.state
    s.board = self.board
    s.piece = nil
    s.next = {}
    s.over = false
    s.paused = false
    s.held = nil
    s.can_hold = true
    s.seed = seed
    s.score = 0
    s.lines = 0
    s.level = 1
    s.last_clear = 0
    s.drop_timer = 0
    s.lock_timer = 0
    s.resets = 0
    self:_spawn()
    return self
end

return engine
