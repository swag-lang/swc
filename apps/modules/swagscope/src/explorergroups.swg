#global internal

using Core, Gui

// The moment the listing measures dates from, or zero for the system clock. Tests set it: the
// groups of a folder must not depend on the day they run.
var g_ExplorerClock: Time.DateTime

func explorerNow()->Time.DateTime => g_ExplorerClock.year ? g_ExplorerClock : Time.DateTime.now()

// What a row shares with the other rows of its group. Keys follow the ascending order of the
// listing, so a key that steps backwards reveals rows that do not stand in the order asked for.
private struct ExplorerGroupKey
{
    directory: bool
    rank:      s64
    extension: string = ""     // Borrowed from the name of the entry, when the rows are ordered by kind.
}

// The last ranks of a date, after those of its months.
private const RankLastDays  = 1_000_000_s64
private const RankYesterday = RankLastDays + 1
private const RankToday     = RankLastDays + 2
private const RankFuture    = RankLastDays + 3

// Where each band of sizes ends, after the band of empty files.
private const SizeBandEnds: [5] u64 = [100 * 1024, 1 << 20, 10 << 20, 100 << 20, 1 << 30]

private impl ExplorerGroupKey
{
    // Reads the key of `entry` under the order of `column`, given the civil day of today.
    func read(entry: *const ExplorerEntry, column: ExplorerColumn, today: s64)->ExplorerGroupKey
    {
        // Folders stand before the files in every order.
        if entry.directory
        {
            return {directory: true}
        }

        switch column
        {
        case .Type:     return {extension: entryExtension(entry.name) orelse ""}
        case .Size:     return {rank: sizeRank(entry.size)}
        case .Created:  return {rank: dateRank(entry.createdWhen, today)}
        case .Accessed: return {rank: dateRank(entry.accessedWhen, today)}
        default:        return {rank: dateRank(entry.when, today)}
        }
    }

    func dateRank(when: Time.DateTime, today: s64)->s64
    {
        if not when.year
        {
            return 0
        }

        let days = today - explorerCivilDay(when)
        switch
        {
        case days < 0:  return RankFuture
        case days == 0: return RankToday
        case days == 1: return RankYesterday
        case days < 7:  return RankLastDays
        default:        return cast(s64, when.year) * 12 + when.month
        }
    }

    func sizeRank(size: u64)->s64
    {
        if not size
        {
            return 0
        }

        var rank = 1_s64
        for end in SizeBandEnds where size >= end
        {
            rank += 1
        }

        return rank
    }

    mtd const compare(other: *const ExplorerGroupKey)->s32
    {
        if .rank != other.rank
        {
            return .rank < other.rank ? -1 : 1
        }

        return .extension == other.extension ? 0 : Text.compareNames(.extension, other.extension)
    }

    mtd const title(column: ExplorerColumn, now: Time.DateTime)->String
    {
        let text = appStrings()
        if .directory
        {
            return text.explore_FilterFolders
        }

        switch column
        {
        case .Type: return .extension.count > 1 ? String.toUpper(.extension[1 to], .Unicode) : text.explore_GroupNoExtension
        case .Size: return .sizeTitle()
        default:    return .dateTitle(now)
        }
    }

    mtd const sizeTitle()->String
    {
        let text = appStrings()
        let band = cast(u64, .rank)
        switch
        {
        case band == 0: return text.explore_GroupSizeEmpty
        case band == 1: return Format.toString(text.explore_GroupSizeUnder, displaySize(SizeBandEnds[0]))
        case band > SizeBandEnds.count: return Format.toString(text.explore_GroupSizeOver, displaySize(SizeBandEnds[SizeBandEnds.count - 1]))

        default: return Format.toString(text.explore_GroupSizeRange,
                                        displaySize(SizeBandEnds[band - 2]),
                                        displaySize(SizeBandEnds[band - 1]))
        }
    }

    mtd const dateTitle(now: Time.DateTime)->String
    {
        let text = appStrings()
        switch .rank
        {
        case 0:             return text.explore_GroupNoDate
        case RankFuture:    return text.explore_GroupFuture
        case RankToday:     return text.explore_GroupToday
        case RankYesterday: return text.explore_GroupYesterday
        case RankLastDays:  return text.explore_GroupLastDays
        default:            break
        }

        let months = Tokenize.split(text.explore_GroupMonths, ';'_rune)
        let month  = months[cast(u64, (.rank - 1) % 12)]
        let year   = (.rank - 1) / 12
        return year == now.year ? String.from(month) : Format.toString(text.explore_DateOtherYear, month, year)
    }
}

// Cuts the rows into the groups their order makes: days then months of a date, one group per
// extension, bands of sizes, with the folders first. Another order makes none.
//
// One pass reads the rows, so a folder of tens of thousands of entries costs less than the sort
// before it. Rows that do not stand in the order named, because it was chosen while a listing was
// still on its way, are left undivided rather than cut at every row.
func explorerGroups(entries: [..] const ExplorerEntry,
                    shown: [..] const u64,
                    sortColumn: u32,
                    descending: bool,
                    now: Time.DateTime)->Array!{ListSection}
{
    var result: #returntype
    let column = SortColumnValues[sortColumn]
    switch column
    {
    case .Type, .Size, .Modified, .Created, .Accessed: break
    default: return result
    }

    let today = explorerCivilDay(now)
    var previous: ExplorerGroupKey
    for index, row in shown
    {
        let key = ExplorerGroupKey.read(ref entries[index], column, today)
        if row and key.directory == previous.directory
        {
            let order = key.compare(ref previous)
            if order == 0
            {
                continue
            }

            if (order < 0) != descending
            {
                result.clear()
                return result
            }
        }
        else if row and key.directory
        {
            result.clear()
            return result
        }

        result.add({firstRow: cast(u32, row), title: key.title(column, now)})
        previous = key
    }

    return result
}

struct ExplorerGroupReading
{
    title: String
    first: u64
    count: u64
}

struct ExplorerGroupsReading
{
    groups: Array!{ExplorerGroupReading}
}

// Builds the command that reports the groups of `explorer`.
func explorerGroupsCommand(explorer: *Explorer)->Commands.Binding
{
    return {spec: {name: ViewerCommands.GroupsRead, title: appStrings().explore_ReadGroups,
                   description: appStrings().help_ReadGroups},
            disabled: not explorer.listingMatchesRequest or explorer.treeMode or explorer.showingPlaces(),
            invoke: func|explorer|(_, arguments, receive) fail
            {
                if arguments.count
                {
                    fail Errors.BadParameterError{"Reading the listing groups takes no arguments"}
                }

                if not receive
                {
                    return
                }

                let groups = ref explorer.groups
                var reading: ExplorerGroupsReading
                for ref group, index in deref groups
                {
                    let end = index + 1 < groups.count ? groups[index + 1].firstRow : explorer.shown.count
                    reading.groups.add({title: group.title, first: group.firstRow, count: end - group.firstRow})
                }

                try receive(reading)
            }}
}
