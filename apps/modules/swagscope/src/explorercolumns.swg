#global #[Swag.StrictSafety]
#global internal

using Core, Gui

// A column of the Details listing. The value is the identity of the column: `sortColumn` and the
// saved set hold it, whatever the columns that are shown. The first four keep the numbers the
// sort commands have always used. The last three belong to the listing of an archive alone.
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
    Location     // Where a search result lies; shown with the results alone, never chosen.
    Packed
    Method
    Permissions
}

const ExplorerColumnValues: [11] ExplorerColumn = [.Name, .Type, .Size, .Modified, .Duration,
                                                   .Created, .Accessed, .Attributes, .Dimensions, .Lines, .Location]

// The columns of the listing of an archive, in the order of its header.
const ArchiveColumnValues: [6] ExplorerColumn = [.Name, .Packed, .Size, .Modified, .Method, .Permissions]

// Every column a listing can be ordered by, at the index `sortColumn` holds.
const SortColumnValues: [14] ExplorerColumn = [.Name, .Type, .Size, .Modified, .Duration, .Created, .Accessed,
                                               .Attributes, .Dimensions, .Lines, .Location, .Packed, .Method, .Permissions]

// The columns of the Details listing a reader chose to see. The name is always there.
struct ExplorerColumns
{
    // The set the listing shows until the reader chooses another one: the columns it has always had.
    const Default = 0b1_1111_u32

    mask: u32 = Default

    // Where the reader put each column, by its value. Equal ranks, as an untouched set has them,
    // keep the order of the listing.
    ranks: [32] u8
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

    // Returns every column a reader can choose, in the order the reader gave them.
    mtd const ordered()->Array!{ExplorerColumn}
    {
        var result: #returntype
        for column in ExplorerColumnValues where column != .Name and column != .Location
        {
            var place = result.count
            while place and .ranks[cast(u32, result[place - 1])] > .ranks[cast(u32, column)]
            {
                place -= 1
            }

            result.insertAt(place, column)
        }

        return result
    }

    // Moves `column` before `before`, or after every other column when `before` is the name, which
    // never follows another.
    mtd move(column, before: ExplorerColumn)
    {
        var order = .ordered()
        order.removeOrdered(column)

        var place = order.count
        for index in order.count where order[index] == before
        {
            place = index
            break
        }

        order.insertAt(place, column)
        for other, index in order
        {
            .ranks[cast(u32, other)] = cast(u8, index + 1)
        }
    }

    // Returns the shown columns, in the order the reader gave them. The location of `located` results
    // follows their name.
    mtd const shown(located = false)->Array!{u32}
    {
        var result: #returntype
        result.add(cast(u32, ExplorerColumn.Name))
        if located
        {
            result.add(cast(u32, ExplorerColumn.Location))
        }

        for column in .ordered() where .has(column)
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
        result.mask  = (.mask & ((1_u32 << cast(u32, ExplorerColumn.Location)) - 1)) | 1
        result.ranks = .ranks
        return result
    }
}

// Returns the title of `column` as the header and the command name write it.
func explorerColumnTitle(column: ExplorerColumn)->string
{
    let text = appStrings()
    switch column
    {
    case .Type:        return text.explore_Type
    case .Size:        return text.explore_Size
    case .Modified:    return text.explore_Modified
    case .Duration:    return text.explore_Duration
    case .Created:     return text.explore_Created
    case .Accessed:    return text.explore_Accessed
    case .Attributes:  return text.explore_Attributes
    case .Dimensions:  return text.explore_Dimensions
    case .Lines:       return text.explore_LinesColumn
    case .Location:    return text.explore_Location
    case .Packed:      return Viewers.Archive.texts().ui_ColPackedBytes
    case .Method:      return Viewers.Archive.texts().ui_ColMethod
    case .Permissions: return Viewers.Archive.texts().ui_Permissions
    default:           return text.explore_Name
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
    case .Location:   return 240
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

// Reports whether only the listing of an archive can be ordered by `column`.
func archiveColumnOnly(column: u32)->bool => column >= ExplorerColumnValues.count

// Returns `column` when a saved order can use it, or the name.
func validSortColumn(column: u32)->u32 =>
    column < SortColumnValues.count and explorerColumnSortable(SortColumnValues[column]) ? column : 0

// Returns the title of an archive column, which writes sizes as exact byte counts. The contents of a
// document are not packed, so they only have a size.
func archiveColumnTitle(column: ExplorerColumn, contents = false)->string =>
    column != .Size ? explorerColumnTitle(column) :
    contents ? Viewers.Archive.texts().ui_ColPlainBytes : Viewers.Archive.texts().ui_ColRawBytes
