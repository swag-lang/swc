#global private

// Advent of Code 2024 Day 8: find antinode positions created by same-frequency
// antenna pairs, using heap-allocated storage and reference types for mutation.

const MaxFrequencies     = 128_u32
const MaxAntennasPerFreq = 32_u32

const SampleInput =
    """
        ............
        ........0...
        .....0......
        .......0....
        ....0.......
        ......A.....
        ............
        ............
        ........A...
        .........A..
        ............
        ............
        """

const SmallInput =
    """
        ..........
        ...#......
        ..........
        ....a.....
        ..........
        .....a....
        ..........
        ......#...
        ..........
        ..........
        """

const TwoFreqInput =
    """
        ..........
        ...#......
        #.........
        ....a.....
        ........a.
        .....a....
        ..#.......
        ......A...
        ..........
        ..........
        """

struct Vec2
{
    x: s32
    y: s32
}

struct AntennaGroup
{
    count:     u32
    positions: [MaxAntennasPerFreq] Vec2
}

struct AntennaMap
{
    width:    u32
    height:   u32
    groups:   [MaxFrequencies] AntennaGroup
    freqUsed: [MaxFrequencies] bool
}

struct AntinodeGrid
{
    width:  u32
    height: u32
    cells:  maybe [*] u8
}

struct ResonanceReport
{
    width:             u32
    height:            u32
    antennaCount:      u32
    frequencyCount:    u32
    simpleAntinodes:   u32
    harmonicAntinodes: u32
}

// ---------------------------------------------------------------------------
// Helpers
// ---------------------------------------------------------------------------

func isLineBreak(ch: u8)->bool
{
    return ch == '\n'_u8 or ch == '\r'_u8
}

func isAntenna(ch: u8)->bool
{
    return (ch >= '0' and ch <= '9') or
           (ch >= 'A' and ch <= 'Z') or
           (ch >= 'a' and ch <= 'z')
}

// ---------------------------------------------------------------------------
// AntinodeGrid: heap-allocated boolean grid with reference-based API
// ---------------------------------------------------------------------------

func initAntinodeGrid(width, height: u32)->AntinodeGrid
{
    var result: AntinodeGrid
    result.width  = width
    result.height = height
    let size = cast(u64, width) * cast(u64, height)
    result.cells = cast(maybe [*] u8, testAlloc(size))
    Swag.assert(result.cells != null)
    let cells = result.cells
    for index in width * height
    {
        cells[cast(u32, index)] = 0_u8
    }
    return result
}

func freeAntinodeGrid(grid: AntinodeGrid)
{
    if grid.cells
    {
        testFree(grid.cells)
    }
}

func markAntinode(grid: *AntinodeGrid, x, y: s32)->bool
{
    if x < 0 or y < 0 or cast(u32, x) >= grid.width or cast(u32, y) >= grid.height
    {
        return false
    }

    let idx   = cast(u32, y) * grid.width + cast(u32, x)
    let cells = unwrap grid.cells
    let isNew = cells[idx] == 0_u8
    cells[idx] = 1_u8
    return isNew
}

func clearGrid(grid: *AntinodeGrid)
{
    let cells = unwrap grid.cells
    for index in grid.width * grid.height
    {
        cells[cast(u32, index)] = 0_u8
    }
}

func countMarked(grid: AntinodeGrid)->u32
{
    var count: u32
    let cells = unwrap grid.cells
    for index in grid.width * grid.height
    {
        if cells[cast(u32, index)] != 0_u8
        {
            count += 1
        }
    }
    return count
}

// ---------------------------------------------------------------------------
// Parsing: fills an AntennaMap through a mutable reference
// ---------------------------------------------------------------------------

func parseAntennaMap(result: *AntennaMap, text: string)
{
    let bytes = cast([..] const u8, text)

    var width: u32
    while width < bytes.count and not isLineBreak(bytes[width])
    {
        width += 1
    }

    result.width = width

    var x: u32
    var y: u32
    for index in bytes.count
    {
        let ch = bytes[index]
        if isLineBreak(ch)
        {
            if x > 0
            {
                Swag.assert(x == width)
                y += 1
                x = 0
            }
            continue
        }

        if isAntenna(ch)
        {
            let freq = cast(u32, ch)
            Swag.assert(freq < MaxFrequencies)
            let group = ref result.groups[freq]
            Swag.assert(group.count < MaxAntennasPerFreq)
            group.positions[group.count] = {x: cast(s32, x), y: cast(s32, y)}
            group.count += 1
            result.freqUsed[freq]        = true
        }

        x += 1
    }

    if x > 0
    {
        y += 1
    }

    result.height = y
}

func countAntennas(map: AntennaMap)->u32
{
    var total: u32
    for index in MaxFrequencies
    {
        total += map.groups[cast(u32, index)].count
    }
    return total
}

func countFrequencies(map: AntennaMap)->u32
{
    var total: u32
    for index in MaxFrequencies
    {
        if map.freqUsed[cast(u32, index)]
        {
            total += 1
        }
    }
    return total
}

// ---------------------------------------------------------------------------
// Antinode computation
// ---------------------------------------------------------------------------

func computeSimpleAntinodes(grid: *AntinodeGrid, map: AntennaMap)
{
    for index in MaxFrequencies
    {
        let freq = cast(u32, index)
        if not map.freqUsed[freq]
        {
            continue
        }

        let group = ref map.groups[freq]
        for a in group.count
        {
            for b in group.count
            {
                if a == b
                {
                    continue
                }

                let pa = group.positions[a]
                let pb = group.positions[b]
                let dx = pb.x - pa.x
                let dy = pb.y - pa.y

                discard markAntinode(grid, pa.x - dx, pa.y - dy)
            }
        }
    }
}

func computeHarmonicAntinodes(grid: *AntinodeGrid, map: AntennaMap)
{
    for index in MaxFrequencies
    {
        let freq = cast(u32, index)
        if not map.freqUsed[freq]
        {
            continue
        }

        let group = ref map.groups[freq]
        for a in group.count
        {
            for b in group.count
            {
                if a == b
                {
                    continue
                }

                let pa = group.positions[a]
                let pb = group.positions[b]
                let dx = pb.x - pa.x
                let dy = pb.y - pa.y

                var cx = pa.x
                var cy = pa.y
                while cx >= 0 and cy >= 0 and cast(u32, cx) < grid.width and cast(u32, cy) < grid.height
                {
                    discard markAntinode(grid, cx, cy)
                    cx -= dx
                    cy -= dy
                }
            }
        }
    }
}

// ---------------------------------------------------------------------------
// Report
// ---------------------------------------------------------------------------

func analyzeResonance(text: string)->ResonanceReport
{
    var map: AntennaMap
    parseAntennaMap(ref map, text)

    var grid = initAntinodeGrid(map.width, map.height)
    defer freeAntinodeGrid(grid)

    var result: ResonanceReport
    result.width          = map.width
    result.height         = map.height
    result.antennaCount   = countAntennas(ref map)
    result.frequencyCount = countFrequencies(ref map)

    computeSimpleAntinodes(ref grid, ref map)
    result.simpleAntinodes = countMarked(ref grid)

    clearGrid(ref grid)

    computeHarmonicAntinodes(ref grid, ref map)
    result.harmonicAntinodes = countMarked(ref grid)

    return result
}

// ---------------------------------------------------------------------------
// Tests
// ---------------------------------------------------------------------------

#test
{
    let sample = analyzeResonance(SampleInput)

    Swag.require(sample.width == 12_u32)
    Swag.require(sample.height == 12_u32)
    Swag.require(sample.antennaCount == 7_u32)
    Swag.require(sample.frequencyCount == 2_u32)
    Swag.require(sample.simpleAntinodes == 14_u32)
    Swag.require(sample.harmonicAntinodes == 34_u32)
}

#test
{
    let small = analyzeResonance(SmallInput)

    Swag.require(small.width == 10_u32)
    Swag.require(small.height == 10_u32)
    Swag.require(small.antennaCount == 2_u32)
    Swag.require(small.frequencyCount == 1_u32)
    Swag.require(small.simpleAntinodes == 2_u32)
    Swag.require(small.harmonicAntinodes == 5_u32)
}

#test
{
    let twoFreq = analyzeResonance(TwoFreqInput)

    Swag.require(twoFreq.width == 10_u32)
    Swag.require(twoFreq.height == 10_u32)
    Swag.require(twoFreq.antennaCount == 4_u32)
    Swag.require(twoFreq.frequencyCount == 2_u32)
    Swag.require(twoFreq.simpleAntinodes == 4_u32)
}
