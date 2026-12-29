#global #[Swag.StrictSafety]
#global internal

using Core

struct HtmlGridTrack
{
    minimum:     HtmlLength = HtmlLength.auto()
    maximum:     HtmlLength = HtmlLength.auto()
    legacyWidth: f32
}

struct HtmlGridArea
{
    name:      u32 = HtmlNoNode
    top:       u64
    left:      u64
    bottom:    u64
    right:     u64
    cellCount: u64
}

struct HtmlGridTemplate
{
    rows:    u64
    columns: u64
    areas:   Array!{HtmlGridArea}
}

struct HtmlGridPlacement
{
    box:    u32
    top:    u64
    left:   u64
    bottom: u64
    right:  u64
}

private func gridNameByte(value: u8)->bool => value >= 0x80 or Latin1.isLetterOrDigit(value) or value == '-' or value == '_'

private func gridSpace(value: u8)->bool => value == ' ' or value == '\t' or value == '\n' or value == '\r' or value == 0x0C

func htmlGridAreaIdentifier(value: string)->bool
{
    if not value.count or
       Latin1.isDigit(value[0]) or
       value == "-" or
       (value[0] == '-' and value.count > 1 and Latin1.isDigit(value[1]))
    {
        return false
    }

    for byte in value where not gridNameByte(byte)
    {
        return false
    }

    let lower = String.from(value).toLower()
    switch lower.toString()
    {
    case "auto", "span", "initial", "inherit", "unset", "revert", "revert-layer", "default": return false
    }

    return true
}

// Parses quoted rows. Period runs are empty cells, and a name must fill its entire rectangle.
func htmlGridTemplateAreas(value: string, pool: *HtmlValuePool)->HtmlGridTemplate
    where ends pool.strings
{
    const TrackLimit = 64_u64
    var grid:  HtmlGridTemplate
    var names: HashTable!{u32, u64}
    var index = 0_u64
    while index < value.count
    {
        if gridSpace(value[index])
        {
            index += 1
            continue
        }

        if grid.rows == TrackLimit or (value[index] != '"' and value[index] != '\'')
        {
            return {}
        }

        var decoded: String
        let token = htmlScanCssString(value, index, ref decoded)
        if not token.valid
        {
            return {}
        }

        index = token.next
        let row    = grid.rows
        let cells  = decoded.toString()
        var cursor = 0_u64
        var column = 0_u64
        while cursor < cells.count
        {
            if gridSpace(cells[cursor])
            {
                cursor += 1
                continue
            }

            if column == TrackLimit
            {
                return {}
            }

            let start = cursor
            if cells[cursor] == '.'
            {
                while cursor < cells.count and cells[cursor] == '.'
                {
                    cursor += 1
                }
            }
            else
            {
                while cursor < cells.count and gridNameByte(cells[cursor])
                {
                    cursor += 1
                }

                if start == cursor
                {
                    return {}
                }

                let name = pool.addString(cells[start until cursor])
                let slot = names.findOrAdd(name)
                if not slot.value
                {
                    grid.areas.add(HtmlGridArea{name, row, column, row + 1, column + 1, 1})
                    slot.value = grid.areas.count
                }
                else
                {
                    let area = ref grid.areas[slot.value - 1]
                    area.left      = Math.min(area.left, column)
                    area.bottom    = row + 1
                    area.right     = Math.max(area.right, column + 1)
                    area.cellCount += 1
                }
            }

            column += 1
        }

        if not column or (grid.columns and grid.columns != column)
        {
            return {}
        }

        grid.columns = column
        grid.rows    += 1
    }

    for area in grid.areas where area.cellCount != (area.bottom - area.top) * (area.right - area.left)
    {
        return {}
    }

    return grid
}

func namedGridBreadth(size: HtmlLength, minimum, maximum: f32, intrinsicAutoMin: bool)->f32
{
    switch size.kind
    {
    case .MinContent: return minimum
    case .MaxContent, .FitContent: return maximum
    case .Auto:       return intrinsicAutoMin ? minimum : maximum
    default:          return 0
    }
}

func namedGridOffsets(tracks: [..] const f32, gap: f32)->Array!{f32}
{
    var result: #returntype
    result.add(0)
    for track in tracks
    {
        result.add(result.back() + track + gap)
    }

    return result
}
