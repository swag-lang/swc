#global #[Swag.StrictSafety]
#global internal
#global namespace Native

using Core

// Names what comes next in the description of the variables of a function.
enum ShownStep: u8
{
    Open         // A part of the code, `count` ranges from `index` on, which holds the variables that follow
    Variable     // Variable `index` of the function
    Close        // The end of the last part that is still open
}

struct ShownEvent
{
    step:  ShownStep
    index: u32
    count: u32
}

// Tells where the code can name each variable of a function: the parts of the code contain each other.
struct ShownScopes
{
    events: Array!{ShownEvent}
    ranges: Array!{Range}     // Parts of the code, in order for each scope
}

impl ShownScopes
{
    func of(places: *const SourcePlaces, function: u64)->ShownScopes
    {
        var result: #returntype
        let code  = ref places.program.module.functions[function]
        let range = places.program.code.functions[function]
        if code.shown.isEmpty() or range.size == 0
        {
            return result
        }

        // What comes from another function, or from nowhere, belongs with the code before it.
        var positions: Array!{u32}
        let rows = places.rowsOf(range)
        var last = code.shownFirst
        positions.reserve(rows.count)
        for ref row in rows
        {
            if row.position != NoValue and
               row.position >= code.shownFirst and
               row.position <= code.shownLast
            {
                last = row.position
            }

            positions.add(last)
        }

        var order: Array!{u32}
        for ref it, i in code.shown where it.type != NoValue
        {
            if it.isParameter
            {
                result.events.add(ShownEvent{.Variable, cast(u32, i), 0})
            }
            else
            {
                order.add(cast(u32, i))
            }
        }

        order.sort(func|code|(a, b) => code.shown[a].position <=> code.shown[b].position)

        struct Opened
        {
            last:  u32     // Last position of the code of the scope
            first: u32     // Its ranges
            count: u32
        }

        var opened: Array!{Opened}
        for i in order
        {
            let it = ref code.shown[i]
            while not opened.isEmpty() and opened.back().last < it.position
            {
                discard opened.popBack()
                result.events.add(ShownEvent{.Close, 0, 0})
            }

            let end   = opened.isEmpty() ? it.last : Math.min(it.last, opened.back().last)
            let first = cast(u32, result.ranges.count)
            for ref row, j in rows where positions[j] >= it.position and positions[j] <= end
            {
                let start = row.at
                let stop  = j + 1 < rows.count ? rows[j + 1].at : range.start + range.size
                if result.ranges.count > first and result.ranges.back().start + result.ranges.back().size == start
                {
                    result.ranges[result.ranges.count - 1].size += stop - start
                }
                else if stop != start
                {
                    result.ranges.add(Range{start, stop - start})
                }
            }

            let count = cast(u32, result.ranges.count) - first
            if count == 0
            {
                continue
            }

            if not opened.isEmpty() and result.isSame(opened.back().first, opened.back().count, first, count)
            {
                result.ranges.resize(first)
            }
            else
            {
                opened.add(Opened{end, first, count})
                result.events.add(ShownEvent{.Open, first, count})
            }

            result.events.add(ShownEvent{.Variable, i, 0})
        }

        for _ in opened.count
        {
            result.events.add(ShownEvent{.Close, 0, 0})
        }

        return result
    }

    private mtd const isSame(first, count, otherFirst, otherCount: u32)->bool
    {
        if count != otherCount
        {
            return false
        }

        for i in count
        {
            if .ranges[first + i].start != .ranges[otherFirst + i].start or .ranges[first + i].size != .ranges[otherFirst + i].size
            {
                return false
            }
        }

        return true
    }
}

// Finds the places in the frames that [[CodeMap.shownPlaces]] holds.
struct ShownFrames
{
    firsts: Array!{u32}     // Place there of the frame of each function
}

impl ShownFrames
{
    func of(program: *const Program)->ShownFrames
    {
        var result: #returntype
        var next = 0_u32
        for ref code in program.module.functions
        {
            result.firsts.add(next)
            next += code.shown.isEmpty() ? 0 : cast(u32, code.shown.count) + 1
        }

        return result
    }
}

// Returns which types something shown needs.
func neededTypes(module: *const IrModule)->Array!{bool}
{
    var result:  #returntype
    var waiting: Array!{u32}
    result.resize(module.shown.types.count)

    func need(result: *Array!{bool}, waiting: *Array!{u32}, type: u32)
    {
        if type != NoValue and not result[type]
        {
            result[type] = true
            waiting.add(type)
        }
    }

    for ref code in module.functions
    {
        need(ref result, ref waiting, code.shownResult)
        for ref it in code.shown
        {
            need(ref result, ref waiting, it.type)
        }
    }

    for ref it in module.shown.globals
    {
        need(ref result, ref waiting, it.type)
    }

    while not waiting.isEmpty()
    {
        let type = ref module.shown.types[waiting.popBack()]
        need(ref result, ref waiting, type.element)
        for i in type.first until type.first + type.members
        {
            need(ref result, ref waiting, module.shown.members[i].type)
        }
    }

    return result
}

// Returns a number of `size` bytes, whose upper bits can be those of a larger one or zeros.
func signedValue(bits, size: u64)->s64
{
    let shift = cast(u32, 64 - Math.min(size, 8) * 8)
    return cast #bit(s64, bits << shift) >> shift
}
