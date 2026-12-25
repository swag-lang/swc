#global private

// Advent of Code 2024 Day 14: robots on a toroidal grid move with constant
// velocity. Part 1: multiply quadrant populations after 100 steps.
// Part 2: find the first step where robots cluster tightly (Christmas tree).
// Exercises: with blocks, explicit numeric casts, compound assignment (*=,
// <<=), .count on fixed arrays, const arithmetic, #[Swag.Mixin].

const SampleInput =
    """
        p=0,4 v=3,-3
        p=6,3 v=-1,-3
        p=10,3 v=-1,2
        p=2,0 v=2,-1
        p=0,0 v=1,3
        p=3,0 v=-2,-2
        p=7,6 v=-1,-3
        p=3,0 v=-1,-2
        p=9,3 v=2,3
        p=7,3 v=-1,2
        p=2,4 v=2,-3
        p=9,5 v=-3,-3
        """

// ---------------------------------------------------------------------------
// Constants via const arithmetic
// ---------------------------------------------------------------------------

const MaxRobots    = 512_u32
const SampleWidth  = 11_s32
const SampleHeight = 7_s32
const Steps        = 100_u32

// Quadrant indices computed at compile time
const QuadTL   = 0_u32
const QuadTR   = 1_u32
const QuadBL   = 2_u32
const QuadBR   = 3_u32
const NumQuads = QuadBR + 1
#assert(NumQuads == 4)

// ---------------------------------------------------------------------------
// Robot struct and parsing
// ---------------------------------------------------------------------------

struct Robot
{
    px: s32
    py: s32
    vx: s32
    vy: s32
}

struct Fleet
{
    bots:  [MaxRobots] Robot
    count: u32
    w:     s32
    h:     s32
}

func parseS32(bytes: [..] const u8, pos: *u32)->s32
{
    var neg = false
    if deref pos < bytes.count and bytes[deref pos] == '-'
    {
        neg       = true
        deref pos += 1
    }

    var val: s32
    for
    {
        if deref pos >= bytes.count
        {
            break
        }
        let ch = bytes[deref pos]
        if ch < '0' or ch > '9'
        {
            break
        }
        val       = val * 10 + cast(s32, (ch - '0'))
        deref pos += 1
    }

    return neg ? -val : val
}

func skipToDigitOrMinus(bytes: [..] const u8, pos: *u32)
{
    for
    {
        if deref pos >= bytes.count
        {
            break
        }
        let ch = bytes[deref pos]
        if ch == '-' or (ch >= '0' and ch <= '9')
        {
            break
        }
        deref pos += 1
    }
}

func parseFleet(text: string, w, h: s32)->Fleet
{
    var fleet: Fleet
    fleet.w = w
    fleet.h = h
    let bytes = cast([..] const u8, text)

    var pos: u32
    for
    {
        if pos >= bytes.count or fleet.count >= MaxRobots
        {
            break
        }

        skipToDigitOrMinus(bytes, ref pos)
        if pos >= bytes.count
        {
            break
        }

        let px = parseS32(bytes, ref pos)
        skipToDigitOrMinus(bytes, ref pos)
        let py = parseS32(bytes, ref pos)
        skipToDigitOrMinus(bytes, ref pos)
        let vx = parseS32(bytes, ref pos)
        skipToDigitOrMinus(bytes, ref pos)
        let vy = parseS32(bytes, ref pos)

        // Use 'with' block to populate the robot
        with fleet.bots[fleet.count]
        {
            .px = px
            .py = py
            .vx = vx
            .vy = vy
        }
        fleet.count += 1
    }

    return fleet
}

// ---------------------------------------------------------------------------
// Simulation
// ---------------------------------------------------------------------------

// Positive modulo (Swag % can return negative for negative dividend)
func posMod(a, m: s32)->s32
{
    let r = a % m
    return r < 0 ? r + m : r
}

// Advance one robot by n steps on a toroidal grid.
func advanceRobot(bot: Robot, n: s32, w, h: s32)->Robot
{
    var result: Robot
    result.vx = bot.vx
    result.vy = bot.vy
    result.px = posMod(bot.px + bot.vx * n, w)
    result.py = posMod(bot.py + bot.vy * n, h)
    return result
}

// ---------------------------------------------------------------------------
// Part 1: quadrant safety factor
// ---------------------------------------------------------------------------

func safetyFactor(fleet: *Fleet, steps: u32)->u64
{
    let midX = fleet.w / 2
    let midY = fleet.h / 2
    var quads: [NumQuads] u32

    for i in fleet.count
    {
        let bot = advanceRobot(fleet.bots[i], cast(s32, steps), fleet.w, fleet.h)

        // Skip robots exactly on the midlines
        if bot.px == midX or bot.py == midY
        {
            continue
        }

        let right:  bool = bot.px > midX
        let bottom: bool = bot.py > midY

        if not right and not bottom
        {
            quads[QuadTL] += 1
        }
        if right and not bottom
        {
            quads[QuadTR] += 1
        }
        if not right and bottom
        {
            quads[QuadBL] += 1
        }
        if right and bottom
        {
            quads[QuadBR] += 1
        }
    }

    // Multiply quadrant counts using compound assignment (*=)
    var result: u64 = 1
    for q in NumQuads
    {
        result *= cast(u64, quads[q])
    }
    return result
}

// ---------------------------------------------------------------------------
// Part 2: find clustering step (Christmas tree)
// ---------------------------------------------------------------------------

// Mixin: compute variance of one coordinate axis.
// Expects caller to have: fleet (*Fleet), step (s32), w/h (s32).
// Injects: axisVariance (u64).
#[Swag.Mixin]
func computeVarianceX(fleet: *Fleet, step: s32)
{
    var sumX:  s64
    var sumX2: s64
    for i in fleet.count
    {
        let bot = advanceRobot(fleet.bots[i], step, fleet.w, fleet.h)
        sumX  += cast(s64, bot.px)
        sumX2 += cast(s64, bot.px) * cast(s64, bot.px)
    }
    let n    = cast(s64, fleet.count)
    let mean = sumX / n
    axisVariance = cast(u64, (sumX2 / n - mean * mean))
}

// Find the step (up to maxSteps) with minimum X-axis variance —
// a proxy for tight horizontal clustering (the tree shape).
func findClusterStep(fleet: *Fleet, maxSteps: u32)->u32
{
    var bestStep: u32
    var bestVar:  u64 = 0xFFFFFFFFFFFFFFFF

    for s in maxSteps
    {
        var axisVariance: u64
        computeVarianceX(fleet, cast(s32, s))
        if axisVariance < bestVar
        {
            bestVar  = axisVariance
            bestStep = cast(u32, s)
        }
    }

    return bestStep
}

// ---------------------------------------------------------------------------
// Tests
// ---------------------------------------------------------------------------

// Const arithmetic
#test
{
    Swag.require(NumQuads == 4_u32)
    Swag.require(QuadBR == 3_u32)
}

// Positive modulo
#test
{
    Swag.require(posMod(7, 5) == 2)
    Swag.require(posMod(-1, 5) == 4)
    Swag.require(posMod(-3, 11) == 8)
    Swag.require(posMod(0, 7) == 0)
    Swag.require(posMod(11, 11) == 0)
}

// Parse fleet with 'with' blocks
#test
{
    let fleet = parseFleet(SampleInput, SampleWidth, SampleHeight)
    Swag.require(fleet.count == 12_u32)
    Swag.require(fleet.w == 11)
    Swag.require(fleet.h == 7)

    // First robot: p=0,4 v=3,-3
    Swag.require(fleet.bots[0].px == 0)
    Swag.require(fleet.bots[0].py == 4)
    Swag.require(fleet.bots[0].vx == 3)
    Swag.require(fleet.bots[0].vy == -3)

    // Last robot: p=9,5 v=-3,-3
    Swag.require(fleet.bots[11].px == 9)
    Swag.require(fleet.bots[11].py == 5)
    Swag.require(fleet.bots[11].vx == -3)
    Swag.require(fleet.bots[11].vy == -3)
}

// Single robot advance
#test
{
    let bot: Robot = Robot{px: 2, py: 4, vx: 2, vy: -3}
    let b1         = advanceRobot(bot, 1, SampleWidth, SampleHeight)
    Swag.require(b1.px == 4)
    Swag.require(b1.py == 1)

    let b5 = advanceRobot(bot, 5, SampleWidth, SampleHeight)
    Swag.require(b5.px == 1)
    Swag.require(b5.py == 3)
}

// .count on fixed array
#test
{
    var quads: [NumQuads] u32
    Swag.require(quads.count == 4)
}

// Safety factor for sample: expected 12
#test
{
    var fleet = parseFleet(SampleInput, SampleWidth, SampleHeight)
    let sf    = safetyFactor(ref fleet, Steps)
    Swag.require(sf == 12_u64)
}

// Explicit numeric casts
#test
{
    let v: s32 = 42
    let b      = cast(bool, v)
    Swag.require(b)
    let f: f32 = cast(f32, v)
    Swag.require(f > 41.0 and f < 43.0)
}

// Compound assignment operators (*=, <<=)
#test
{
    var a: u64 = 3
    a *= 7
    Swag.require(a == 21_u64)
    var b: u32 = 1
    b <<= 4
    Swag.require(b == 16_u32)
    b >>= 2
    Swag.require(b == 4_u32)
}

// Mixin: variance computation injects axisVariance
#test
{
    var fleet = parseFleet(SampleInput, SampleWidth, SampleHeight)
    var axisVariance: u64
    computeVarianceX(ref fleet, 0)
    Swag.require(axisVariance > 0_u64)
}

// Clustering: bestStep should be in valid range
#test
{
    var fleet = parseFleet(SampleInput, SampleWidth, SampleHeight)
    let best  = findClusterStep(ref fleet, 20)
    Swag.require(best < 20_u32)
}

// Edge case: single robot at origin
#test
{
    var fleet: Fleet
    fleet.w     = 5
    fleet.h     = 5
    fleet.count = 1
    with fleet.bots[0]
    {
        .px = 0
        .py = 0
        .vx = 1
        .vy = 1
    }

    // After 3 steps: (3,3)
    let bot = advanceRobot(fleet.bots[0], 3, 5, 5)
    Swag.require(bot.px == 3)
    Swag.require(bot.py == 3)

    // After 7 steps: (7%5, 7%5) = (2,2)
    let bot2 = advanceRobot(fleet.bots[0], 7, 5, 5)
    Swag.require(bot2.px == 2)
    Swag.require(bot2.py == 2)
}

// Edge case: robot wrapping negative velocity
#test
{
    var fleet: Fleet
    fleet.w     = 5
    fleet.h     = 5
    fleet.count = 1
    with fleet.bots[0]
    {
        .px = 1
        .py = 1
        .vx = -3
        .vy = -3
    }

    // After 1 step: (1-3, 1-3) = (-2,-2) → (3,3)
    let bot = advanceRobot(fleet.bots[0], 1, 5, 5)
    Swag.require(bot.px == 3)
    Swag.require(bot.py == 3)
}
