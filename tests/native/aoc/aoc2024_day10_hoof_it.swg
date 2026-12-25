#global private

// Advent of Code 2024 Day 10: find hiking trails on a topographic map where
// each step increases height by exactly 1 from 0 to 9.
// Part 1 (score): count distinct 9-height cells reachable from each trailhead.
// Part 2 (rating): count total distinct paths from each trailhead to any 9.
// Exercises: nested functions, #static if/else, const from func, Swag.min/Swag.max,
// 0 until N range, #[Swag.Discardable], tuple-like struct returns.

const MaxDim     = 64_u32
const NumHeights = 10_u32

const SampleInput =
    """
        89010123
        78121874
        87430965
        96549874
        45678903
        32019012
        01329801
        10456732
        """

const TinyInput =
    """
        0123
        1234
        8765
        9876
        """

const SingleInput = "9"

// ---------------------------------------------------------------------------
// Compile-time configuration
// ---------------------------------------------------------------------------

const TrailStart: u8 = 0
const TrailEnd:   u8 = 9

#static if TrailEnd > TrailStart
{
    const TrailLength = TrailEnd - TrailStart
}
else
{
    const TrailLength = 0_u8
}

#assert(TrailLength == 9)

// ---------------------------------------------------------------------------
// Grid parsing
// ---------------------------------------------------------------------------

struct Grid
{
    cells:  [MaxDim * MaxDim] u8
    width:  u32
    height: u32
}

const Directions: [4] [2] s32 = [[-1, 0], [1, 0], [0, -1], [0, 1]]

func countDirections()->u32
{
    return 4
}

const NumDirections = countDirections()
#assert(NumDirections == 4)

func parseGrid(text: string)->Grid
{
    let bytes = cast([..] const u8, text)
    var result: Grid

    var col: u32
    for index in bytes.count
    {
        let ch = bytes[index]
        if ch == '\n' or ch == '\r'
        {
            if col > 0
            {
                if result.height == 0
                {
                    result.width = col
                }
                result.height += 1
                col = 0
            }
            continue
        }

        result.cells[result.height * MaxDim + col] = ch - '0'
        col += 1
    }

    if col > 0
    {
        result.width  = Swag.max(result.width, col)
        result.height += 1
    }

    return result
}

#[Swag.Inline]
func cellAt(grid: Grid, row, col: u32)->u8
{
    Swag.assert(row < grid.height and col < grid.width)
    return grid.cells[row * MaxDim + col]
}

// ---------------------------------------------------------------------------
// Trail finding: score (distinct 9s) and rating (distinct paths)
// ---------------------------------------------------------------------------

struct TrailResult
{
    score:  u32
    rating: u32
}

#[Swag.Discardable]
func addTrailResult(a, b: TrailResult)->TrailResult
{
    return {score: a.score + b.score, rating: a.rating + b.rating}
}

// Nested function: DFS from a cell, returns number of distinct paths to any 9.
// scoreOut is incremented for each newly-discovered 9-cell.
func dfs(g: Grid, row, col: u32, vis: [..] bool, scoreOut: *u32)->u32
{
    let h = cellAt(g, row, col)
    if h == TrailEnd
    {
        let idx = row * MaxDim + col
        if not vis[idx]
        {
            vis[idx]       = true
            deref scoreOut += 1
        }
        return 1
    }

    var paths: u32
    let nextH = h + 1
    for dirIdx in 0 until NumDirections
    {
        let dr = Directions[dirIdx][0]
        let dc = Directions[dirIdx][1]
        let nr = cast(s32, row) + dr
        let nc = cast(s32, col) + dc

        if nr < 0 or nc < 0 or cast(u32, nr) >= g.height or cast(u32, nc) >= g.width
        {
            continue
        }
        if cellAt(g, cast(u32, nr), cast(u32, nc)) != nextH
        {
            continue
        }

        paths += dfs(g, cast(u32, nr), cast(u32, nc), vis, scoreOut)
    }

    return paths
}

func findTrails(grid: Grid)->TrailResult
{
    var visited:     [MaxDim * MaxDim] bool
    var totalScore:  u32
    var totalRating: u32

    for row in grid.height
    {
        for col in grid.width
        {
            if cellAt(grid, row, col) != TrailStart
            {
                continue
            }

            // Clear visited for this trailhead
            for index in grid.height
            {
                let r = cast(u32, index)
                for idx in grid.width
                {
                    let c = cast(u32, idx)
                    visited[r * MaxDim + c] = false
                }
            }

            let rating = dfs(grid, row, col, visited, ref totalScore)
            totalRating += rating
        }
    }

    return {score: totalScore, rating: totalRating}
}

// ---------------------------------------------------------------------------
// Report
// ---------------------------------------------------------------------------

struct HikingReport
{
    width:       u32
    height:      u32
    trailheads:  u32
    totalScore:  u32
    totalRating: u32
}

func analyzeTrails(text: string)->HikingReport
{
    var grid = parseGrid(text)

    var result: HikingReport
    result.width  = grid.width
    result.height = grid.height

    for row in grid.height
    {
        for col in grid.width
        {
            if cellAt(ref grid, row, col) == 0
            {
                result.trailheads += 1
            }
        }
    }

    let trails = findTrails(ref grid)
    result.totalScore  = trails.score
    result.totalRating = trails.rating

    return result
}

// ---------------------------------------------------------------------------
// Tests
// ---------------------------------------------------------------------------

#test
{
    let sample = analyzeTrails(SampleInput)

    Swag.require(sample.width == 8_u32)
    Swag.require(sample.height == 8_u32)
    Swag.require(sample.trailheads == 9_u32)
    Swag.require(sample.totalScore == 36_u32)
    Swag.require(sample.totalRating == 81_u32)
}

#test
{
    let tiny = analyzeTrails(TinyInput)

    Swag.require(tiny.width == 4_u32)
    Swag.require(tiny.height == 4_u32)
    Swag.require(tiny.trailheads == 1_u32)
    Swag.require(tiny.totalScore == 1_u32)
    Swag.require(tiny.totalRating == 16_u32)
}

#test
{
    let single = analyzeTrails(SingleInput)

    Swag.require(single.width == 1_u32)
    Swag.require(single.height == 1_u32)
    Swag.require(single.trailheads == 0_u32)
    Swag.require(single.totalScore == 0_u32)
    Swag.require(single.totalRating == 0_u32)
}

#test
{
    Swag.require(NumDirections == 4_u32)
    let a: TrailResult = TrailResult{score: 10, rating: 20}
    let b: TrailResult = TrailResult{score: 5, rating: 15}
    let c = addTrailResult(a, b)
    Swag.require(c.score == 15_u32)
    Swag.require(c.rating == 35_u32)
}
