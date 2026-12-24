#global private

// Real-life example: estimate the largest rectangular tile replacement zone
// using any two marked corner tiles from a floor survey.

struct Point2
{
    x: u32
    y: u32
}

struct RectangleEstimate
{
    pointCount: u32
    bestArea:   u64
    bestLeft:   u32
    bestRight:  u32
    bestTop:    u32
    bestBottom: u32
}

func absDiff(lhs, rhs: u32)->u32
{
    return lhs > rhs ? lhs - rhs : rhs - lhs
}

func parseNumber(bytes: [..] const u8, index: *u32)->u32
{
    var result: u32

    while deref index < bytes.count and bytes[deref index] >= '0' and bytes[deref index] <= '9'
    {
        result      = result * 10_u32 + cast(u32, (bytes[deref index] - '0'))
        deref index += 1
    }

    return result
}

func parsePoint(text: string)->Point2
{
    let bytes = cast([..] const u8, text)

    var index:  u32
    var result: Point2

    result.x = parseNumber(bytes, ref index)
    index    += 1
    result.y = parseNumber(bytes, ref index)
    return result
}

func estimateReplacementArea(pointLines: [..] const string)->RectangleEstimate
{
    Swag.assert(pointLines.count > 1)
    Swag.assert(pointLines.count <= 24)

    var points: [24] Point2
    var result: RectangleEstimate

    for line, index in pointLines
    {
        points[index] = parsePoint(line)
    }

    result.pointCount = cast(u32, pointLines.count)

    for lhs in pointLines.count
    {
        if cast(u32, lhs) + 1 >= pointLines.count
        {
            continue
        }

        for rhs in cast(u32, lhs) + 1 to pointLines.count - 1
        {
            let a      = points[lhs]
            let b      = points[rhs]
            let width  = cast(u64, absDiff(a.x, b.x)) + 1_u64
            let height = cast(u64, absDiff(a.y, b.y)) + 1_u64
            let area   = width * height

            if area > result.bestArea
            {
                result.bestArea   = area
                result.bestLeft   = a.x < b.x ? a.x : b.x
                result.bestRight  = a.x > b.x ? a.x : b.x
                result.bestTop    = a.y < b.y ? a.y : b.y
                result.bestBottom = a.y > b.y ? a.y : b.y
            }
        }
    }

    return result
}

#test
{
    const sampleTiles: [8] string =
        [
        "7,1",
        "11,1",
        "11,7",
        "9,7",
        "9,5",
        "2,5",
        "2,3",
        "7,3"
        ]

    let sampleEstimate = estimateReplacementArea(sampleTiles)

    Swag.require(sampleEstimate.pointCount == 8_u32)
    Swag.require(sampleEstimate.bestArea == 50_u64)
    Swag.require(sampleEstimate.bestLeft == 2_u32)
    Swag.require(sampleEstimate.bestRight == 11_u32)
    Swag.require(sampleEstimate.bestTop == 1_u32)
    Swag.require(sampleEstimate.bestBottom == 5_u32)

    const lobbyTiles: [6] string =
        [
        "3,2",
        "8,2",
        "8,6",
        "4,9",
        "1,9",
        "1,4"
        ]

    let lobbyEstimate = estimateReplacementArea(lobbyTiles)

    Swag.require(lobbyEstimate.pointCount == 6_u32)
    Swag.require(lobbyEstimate.bestArea == 64_u64)
    Swag.require(lobbyEstimate.bestLeft == 1_u32)
    Swag.require(lobbyEstimate.bestRight == 8_u32)
    Swag.require(lobbyEstimate.bestTop == 2_u32)
    Swag.require(lobbyEstimate.bestBottom == 9_u32)
}
