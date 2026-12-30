#global private

// Checks the table of 'Swag.Rects' on places that a damaged file could give, and against a slow count of each element.

const Wide = Swag.U32.Max

func isValid(count, stride: u64, rects: [..] const Swag.Rect2)->bool
{
    var values: [64] u8
    return isApart(values[until count], stride, rects)
}

func isApart(values: [..] u8, stride: u64, rects: [..] const Swag.Rect2)->bool
{
    catch
    {
        let made = try Swag.rectsOf(values, stride, rects)
        Swag.require(made.count() == rects.count)
    } as e
    {
        Swag.require(e is Swag.PartsMeet)
        return false
    }

    return true
}

#test
{
    // Nothing to write.
    Swag.require(isValid(64, 8, []))
    Swag.require(isValid(0, 0, []))
    Swag.require(isValid(0, 0, [{5, 5, 0, 3}, {5, 5, 3, 0}]))
    Swag.require(isValid(64, 8, [{0, 0, 8, 8}, {2, 2, 0, 3}, {Wide, Wide, 3, 0}]))

    // Edges that touch, and corners.
    Swag.require(isValid(64, 8, [{0, 0, 4, 4}, {4, 0, 4, 4}, {0, 4, 4, 4}, {4, 4, 4, 4}]))
    Swag.require(isValid(64, 8, [{4, 4, 4, 4}, {0, 0, 4, 4}]))
    Swag.require(isValid(64, 8, [{0, 0, 8, 3}, {0, 3, 8, 5}]))

    // One that meets another one: the same, by one element, inside, and across.
    Swag.require(not isValid(64, 8, [{1, 1, 2, 2}, {1, 1, 2, 2}]))
    Swag.require(not isValid(64, 8, [{0, 0, 4, 4}, {3, 3, 4, 4}]))
    Swag.require(not isValid(64, 8, [{0, 0, 8, 8}, {3, 3, 1, 1}]))
    Swag.require(not isValid(64, 8, [{3, 3, 1, 1}, {0, 0, 8, 8}]))
    Swag.require(not isValid(64, 8, [{0, 3, 8, 1}, {3, 0, 1, 8}]))

    // Outside, with rows that are shorter than a rectangle, or without any.
    Swag.require(not isValid(64, 8, [{5, 0, 4, 1}]))
    Swag.require(not isValid(64, 8, [{0, 5, 1, 4}]))
    Swag.require(not isValid(64, 4, [{0, 0, 5, 1}]))
    Swag.require(not isValid(64, 0, [{0, 0, 1, 1}]))
    Swag.require(not isValid(0, 8, [{0, 0, 1, 1}]))

    // The last row can be shorter.
    Swag.require(isValid(20, 8, [{0, 2, 4, 1}]))
    Swag.require(not isValid(20, 8, [{0, 2, 5, 1}]))
    Swag.require(isValid(20, 8, [{4, 0, 4, 2}]))

    // Sums that do not fit in the type of the places.
    Swag.require(not isValid(64, 8, [{Wide, 0, 1, 1}]))
    Swag.require(not isValid(64, 8, [{Wide, 0, Wide, 1}]))
    Swag.require(not isValid(64, 8, [{0, Wide, 1, 1}]))
    Swag.require(not isValid(64, 8, [{0, Wide, 1, Wide}]))
    Swag.require(not isValid(64, Swag.U64.Max, [{0, 1, 1, 1}]))
    Swag.require(not isValid(64, Swag.U64.Max, [{0, Wide, 1, Wide}]))
    Swag.require(isValid(64, Swag.U64.Max, [{0, 0, 64, 1}]))
}

#test
{
    // Random tables, most of them with few rectangles that meet.
    var state = 1_u32
    var seen: [2] u32
    for turn in 4000
    {
        var rects:  [12] Swag.Rect2
        var filled: [160] u8
        let count    = 1 + turn % 12
        var areApart = true
        for i in count
        {
            var places: [4] u32
            for ref place in places
            {
                state       = state * #wrap 1664525 + #wrap 1013904223
                deref place = state >> 16
            }

            let rect = Swag.Rect2{places[0] % 13, places[1] % 8, 1 + places[2] % 3, 1 + places[3] % 2}
            rects[i] = rect
            for y in rect.top until rect.top + rect.height
            {
                for x in rect.left until rect.left + rect.width
                {
                    let at = y * 16 + x
                    areApart   = areApart and filled[at] == 0
                    filled[at] = 1
                }
            }
        }

        Swag.require(isApart(filled, 16, rects[until count]) == areApart)
        seen[areApart ? 1 : 0] += 1
    }

    Swag.require(seen[0] > 500 and seen[1] > 500)
}

#test
{
    // A turn has the elements of its rectangle and no other one.
    var values: [80] u32
    let places: [4] Swag.Rect2 = [{0, 0, 3, 5}, {3, 0, 13, 1}, {3, 1, 6, 4}, {9, 9, 0, 0}]
    let rects = expect Swag.rectsOf(values, 16, places)
    parallel for |const rects| index in rects.count()
    {
        let rect = rects[index]
        for y in rect.count()
        {
            for x in rect.width()
            {
                rect[y][x] += cast(u32, index) + 1
            }
        }
    }

    Swag.require(values[0] == 1 and values[2] == 1 and values[64] == 1)
    Swag.require(values[3] == 2 and values[15] == 2 and values[16 + 9] == 0)
    Swag.require(values[16 + 3] == 3 and values[64 + 8] == 3 and values[64 + 9] == 0)
    Swag.require(rects[3].count() == 0 and rects[3].width() == 0)

    // The runs give each rectangle once.
    var runs = rects.runs(3)
    Swag.require(runs.count() == 3 and rects.runs(9).count() == 4)
    var next: u64
    for _ in runs.count()
    {
        let run = runs.take()
        Swag.require(run.first() == next)
        for i in run.count()
        {
            Swag.require(run[i].count() == places[next + i].height)
        }

        next += run.count()
    }

    Swag.require(next == 4)
}

#test
{
    // Thousands of rectangles beside each other.
    const Side = 128_u64
    var values: [Side * Side] u8
    var places: [Side * Side] Swag.Rect2
    for i in places.count
    {
        places[i] = {cast(u32, (i * 5 + 3) % Side), cast(u32, i / Side), 1, 1}
    }

    Swag.require(isApart(values, Side, places))
    places[9000].top = 3
    Swag.require(not isApart(values, Side, places))
}
