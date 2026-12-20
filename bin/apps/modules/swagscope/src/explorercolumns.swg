#global internal

using Core, Gui

// A column of the Details listing. The value is the identity of the column: `sortColumn` and the
// saved set hold it, whatever the columns that are shown. The first four keep the numbers the
// sort commands have always used.
enum ExplorerColumn
{
    Name
    Type
    Size
    Modified
    Duration
    Created
    Accessed
    Attributes
    Dimensions
    Lines
}

const ExplorerColumnValues: [10] ExplorerColumn = [.Name, .Type, .Size, .Modified, .Duration,
                                                   .Created, .Accessed, .Attributes, .Dimensions, .Lines]

// The columns of the Details listing a reader chose to see. The name is always there.
struct ExplorerColumns
{
    // The set the listing shows until the reader chooses another one: the columns it has always had.
    const Default = 0b1_1111_u32

    mask: u32 = Default
}

impl ExplorerColumns
{
    // Reports whether `column` is shown. The name always is.
    mtd const has(column: ExplorerColumn)->bool => column == .Name or (.mask & (1_u32 << cast(u32, column))) != 0

    // Shows or hides `column`; the name stays.
    mtd set(column: ExplorerColumn, shown: bool)
    {
        if column == .Name
        {
            return
        }

        let bit = 1_u32 << cast(u32, column)
        .mask = shown ? .mask | bit : .mask & ~bit
    }

    // Returns the shown columns, in the order of the listing.
    mtd const shown()->Array!{u32}
    {
        var result: #returntype
        for column in ExplorerColumnValues where .has(column)
        {
            result.add(cast(u32, column))
        }

        return result
    }

    // Returns the set with every value that is not a column removed and the name added back, so a
    // saved set that is damaged or comes from a later version still shows a usable listing.
    mtd const normalized()->ExplorerColumns
    {
        var result: #returntype
        result.mask = (.mask & ((1_u32 << ExplorerColumnValues.count) - 1)) | 1
        return result
    }
}

// Returns the title of `column` as the header and the command name write it.
func explorerColumnTitle(column: ExplorerColumn)->string
{
    let text = appStrings()
    switch column
    {
    case .Type:       return text.explore_Type
    case .Size:       return text.explore_Size
    case .Modified:   return text.explore_Modified
    case .Duration:   return text.explore_Duration
    case .Created:    return text.explore_Created
    case .Accessed:   return text.explore_Accessed
    case .Attributes: return text.explore_Attributes
    case .Dimensions: return text.explore_Dimensions
    case .Lines:      return text.explore_LinesColumn
    default:          return text.explore_Name
    }
}

// Returns the width a column starts with, and the one "Reset Columns" gives it back.
func explorerColumnWidth(column: ExplorerColumn)->f32
{
    switch column
    {
    case .Type:       return 96
    case .Size:       return 88
    case .Modified, .Created, .Accessed: return 140
    case .Duration:   return 80
    case .Attributes: return 96
    case .Dimensions: return 110
    case .Lines:      return 72
    default:          return 320
    }
}

// Keeps the date and time in fixed positions on every Details row.
func explorerDetailTime(time: Time.DateTime, language: string)->String
{
    if not time.isValid()
    {
        return {}
    }

    let dayFirst = language == "fr"
    return Format.toString("%{02}/%{02}/%{04}  %{02}:%{02}",
                           dayFirst ? time.day : time.month,
                           dayFirst ? time.month : time.day,
                           time.year,
                           time.hour,
                           time.minute)
}

// Reports whether the listing can be ordered by `column`. A duration is read from the previews
// after the listing is shown, so an order on it would not hold.
func explorerColumnSortable(column: ExplorerColumn)->bool => column != .Duration
