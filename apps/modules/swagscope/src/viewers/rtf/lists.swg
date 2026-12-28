#global internal
#global namespace Viewers.Rtf

using Core

const ListLevels = 9

// One level of a list definition.
struct ListLevel
{
    format: u32     // The `\levelnfc` number format; 23 is a bullet.
    start:  s32 = 1
    follow: u32     // 0 a tab, 1 a space, 2 nothing.
    font:   u32 = Swag.U32.Max
    left:   s32
    first:  s32
    legal:  bool             // Every number of the label is decimal.
    text:   Array!{rune}     // The label, where a value under 9 stands for the number of that level.
}

private struct ListDefinition
{
    id:       s32
    levels:   Array!{ListLevel}
    counters: [ListLevels] s32
    counted:  [ListLevels] bool
}

private struct ListOverride
{
    list:   u64 = Swag.U64.Max
    starts: [ListLevels] s32
    states: [ListLevels] bool     // The level restarts the first time the override uses it.
}

// The list definitions of a document, the overrides its paragraphs name, and the numbers reached so far.
struct ListCatalog
{
    private lists:     Array!{ListDefinition}
    private overrides: HashTable!{u32, ListOverride}
    end: u64
}

// Writes `value` the way a level's number format does. Word repeats a letter past the end of the alphabet.
func formatNumber(value: s32, format: u32)->String
{
    switch format
    {
    case 1, 2 where value > 0 and value < 4000:
        let values: [13] s32    = [1000, 900, 500, 400, 100, 90, 50, 40, 10, 9, 5, 4, 1]
        let digits: [13] string = ["M", "CM", "D", "CD", "C", "XC", "L", "XL", "X", "IX", "V", "IV", "I"]
        var result: String
        var current = value
        for step, index in values
        {
            while current >= step
            {
                result  += digits[index]
                current -= step
            }
        }

        return format == 1 ? result : result.toLower()

    case 3, 4 where value > 0 and value <= 26 * 32:
        var result: String
        let letter = cast(u8, (value - 1) % 26) + (format == 3 ? 'A'_u8 : 'a'_u8)
        for _ in (value - 1) / 26 + 1
        {
            result.append(letter)
        }

        return result

    case 5:
        let teen   = value % 100 >= 11 and value % 100 <= 13
        let suffix = teen ? "th" : value % 10 == 1 ? "st" : value % 10 == 2 ? "nd" : value % 10 == 3 ? "rd" : "th"
        var result = Format.toString("%", value)
        result += suffix
        return result

    case 22 where value >= 0 and value < 10:
        return Format.toString("0%", value)

    case 255:
        return {}

    default:
        return Format.toString("%", value)
    }
}

impl ListCatalog
{
    mtd readTable(source: [..] const u8, start, parentDepth: u64) fail
    {
        var scan       = Scanner.create(source, start, parentDepth)
        var token: Token
        var list:  ListDefinition
        var level: ListLevel
        var listDepth  = 0_u64     // The depth of the group being read as a list, a level or a label, or 0.
        var levelDepth = 0_u64
        var textDepth  = 0_u64
        var room       = Swag.U32.Max     // Characters left in the label, once its length is read.

        func add(level: *ListLevel, room: *u32, value: rune)
        {
            if deref room and deref room != Swag.U32.Max
            {
                level.text.add(value)
                deref room -= 1
            }
        }

        while try scan.next(ref token)
        {
            switch #complete token.kind
            {
            case .Open:
                continue

            case .Close:
                if textDepth and scan.depth < textDepth
                {
                    textDepth = 0
                }
                else if levelDepth and scan.depth < levelDepth
                {
                    levelDepth = 0
                    if list.levels.count < ListLevels
                    {
                        list.levels.add(level)
                    }
                }
                else if listDepth and scan.depth < listDepth
                {
                    listDepth = 0
                    if .lists.count < 4096
                    {
                        .lists.add(list)
                    }
                }

            case .Bytes:
                if not textDepth or scan.depth != textDepth
                {
                    continue
                }

                for byte in token.bytes
                {
                    if room == Swag.U32.Max and token.escaped
                    {
                        room = Math.min(cast(u32, byte), 64)
                    }
                    else
                    {
                        add(ref level, ref room, byte < 128 ? cast(rune, byte) : codePageRune(byte, 1252))
                    }
                }

            case .Control:
                let control = token.control
                let number  = control.number
                if textDepth and scan.depth == textDepth
                {
                    if control.word == "u"
                    {
                        add(ref level, ref room, cast(rune, cast(u32, number & 0xFFFF)))
                        scan.skipFallback(1)
                    }
                    else if control.symbol == '\\' or control.symbol == '{' or control.symbol == '}'
                    {
                        add(ref level, ref room, cast(rune, control.symbol))
                    }

                    continue
                }

                switch control.word
                {
                case "list":
                    list      = {}
                    listDepth = scan.depth

                case "listlevel":
                    level      = {}
                    levelDepth = scan.depth

                case "listid" where listDepth and scan.depth == listDepth:
                    list.id = number

                case "leveltext" where levelDepth:
                    level.text.clear()
                    textDepth = scan.depth
                    room      = Swag.U32.Max
                }

                if levelDepth and scan.depth == levelDepth
                {
                    readLevel(ref level, ref control)
                }
            }
        }

        .end = scan.at
    }

    private func readLevel(level: *ListLevel, control: *const Control)
    {
        let number = control.number
        switch control.word
        {
        case "levelnfc", "levelnfcn": level.format = cast(u32, Math.max(number, 0))
        case "levelstartat": level.start = Math.clamp(number, 0, 100_000)
        case "levelfollow":  level.follow = cast(u32, Math.max(number, 0))
        case "levellegal":   level.legal = number != 0
        case "f":            level.font = cast(u32, Math.max(number, 0))
        case "li":           level.left = Math.clamp(number, -31680, 31680)
        case "fi":           level.first = Math.clamp(number, -31680, 31680)
        }
    }

    mtd readOverrides(source: [..] const u8, start, parentDepth: u64) fail
    {
        var scan   = Scanner.create(source, start, parentDepth)
        var token: Token
        var entry: ListOverride
        var id     = 0_u32
        var level  = -1_s32
        var starts = false
        while try scan.next(ref token)
        {
            if token.kind == .Open and scan.depth == 1
            {
                entry = {}
                id    = 0
                level = -1
            }
            else if token.kind == .Close and not scan.depth
            {
                if id and .overrides.count < 8192
                {
                    .overrides.add(id, entry)
                }
            }

            if token.kind != .Control
            {
                continue
            }

            let number = token.control.number
            switch token.control.word
            {
            case "listid" where scan.depth == 1:
                for ref list, index in .lists where list.id == number
                {
                    entry.list = index
                    break
                }

            case "ls" where scan.depth == 1 and number > 0:
                id = cast(u32, number)

            case "lfolevel":
                level  += 1
                starts = false

            case "listoverridestartat":
                starts = true

            case "levelstartat" where starts and level >= 0 and level < ListLevels:
                entry.starts[level] = Math.clamp(number, 0, 100_000)
                entry.states[level] = true
            }
        }

        .end = scan.at
    }

    mtd const level(id, index: u32)->maybe *const ListLevel
    {
        let entry = .overrides.tryFind(id)
        if not entry or entry.value.list >= .lists.count
        {
            return null
        }

        let list = ref .lists[entry.value.list]
        return index < list.levels.count ? ref list.levels[index] : null
    }

    // Counts one more paragraph of the level and returns the characters of its label.
    mtd advance(id, index: u32)->Array!{rune}
    {
        var result: #returntype
        let level = .level(id, index)
        if not level
        {
            return result
        }

        let entry = unwrap .overrides.tryFind(id)
        let list  = ref .lists[entry.value.list]
        for upper in index + 1 where not list.counted[upper] or entry.value.states[upper]
        {
            // The first use of a level starts it, one before its first number when this paragraph counts it.
            let start = entry.value.states[upper] ? entry.value.starts[upper] : list.levels[upper].start
            entry.value.states[upper] = false
            list.counted[upper]       = true
            list.counters[upper]      = upper == index ? start - 1 : start
        }

        list.counters[index] += 1
        for lower in index + 1 until ListLevels
        {
            list.counted[lower] = false
        }

        for value in level.text
        {
            if value >= ListLevels
            {
                result.add(value)
                continue
            }

            let named = cast(u64, value)
            if named >= list.levels.count
            {
                continue
            }

            let format = level.legal and named != index ? 0_u32 : list.levels[named].format
            for byte in formatNumber(list.counters[named], format)
            {
                result.add(cast(rune, byte))
            }
        }

        return result
    }
}
