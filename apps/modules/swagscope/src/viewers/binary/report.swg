#global #[Swag.StrictSafety]
#global internal
#global namespace Viewers.Binary

using Core

// Written where a structure names a value the file does not hold.
const NoValue = "--"

// Longest run of repeated entries a report writes before it says how many were left out.
//
// An import table with twelve thousand symbols is a scroll bar, not information. Every list stops
// here and records the remainder, so a report stays readable whatever the file's size.
const ListLimit = 512_u64

// Kinds of row a report is read in.
enum RowKind
{
    Group     // A named structure whose fields are the rows under it.
    Field     // One decoded value.
    Note      // A remark about what the file did not let the reader see.
}

// One row of an extracted report.
struct Row
{
    kind:       RowKind
    level:      u32        // Depth in the structure tree.
    label:      String     // Field or structure name.
    value:      String     // The value, in the spelling its type is read in.
    detail:     String     // What the value means: a machine name, a flag list, a target.
    storedName: String     // Original spelling copied alongside a decoded name.
    offset:     u64 = Swag.U64.Max     // Absolute file offset the value was read at, when it has one.
    length:     u64        // Number of bytes the row covers.
    open:       bool       // Whether a group starts expanded.
}

// One section as the report page draws it: its name and the bytes it stores.
struct OverviewSection
{
    name: String
    size: u64
}

// One library a file imports from: the first names it takes, and how many it takes in all.
struct OverviewLibrary
{
    name:    String
    symbols: Array!{String}
    count:   u64
}

// What the report page shows of a file before any structure: what it is in a few words, its
// figures, its sections and what it imports.
//
// A reader fills what its format has; a format with no sections leaves them empty, and the page
// shows only what is there.
struct Overview
{
    identity:  Array!{String}     // Format, machine, kind, signature: the words of the identity line.
    sections:  Array!{OverviewSection}
    libraries: Array!{OverviewLibrary}
    imports:   u64     // Symbols imported from every library.
    entropy:   f32     // Bits per byte over the beginning of the file.
    strings:   u64     // Runs of readable text long enough to be words.
}

// Libraries the overview keeps with their names, and names it keeps per library.
const OverviewLibraryLimit = 64_u64
const OverviewSymbolLimit  = 3_u64

// Everything one file was made to say, as a flat sequence of levelled rows.
//
// A tree of owning nodes would carry the same information, but every consumer walks the rows in
// order — the view builds its lines in one pass, the clipboard writes them in one pass, and a
// jump maps a file offset by scanning them — so the depth is carried on the rows themselves.
// Most attachments of one mail message a viewer keeps for extraction, and most decoded bytes it
// keeps in all.
const MailAttachmentLimit = 256_u64
const MailAttachmentBytes = 64 * 1024 * 1024_u64

// One attachment of a mail message, decoded and held until the reader extracts it.
struct MailAttachment
{
    name: String
    data: Array!{u8}
}

struct Report
{
    attachments:     Array!{MailAttachment}     // Attachments of a mail message that can be extracted.
    attachmentBytes: u64        // Decoded bytes held in `attachments`.
    formatName:      String     // Short name of the format that was recognized.
    summary:         String     // One line for the host's information bar.
    rows:            Array!{Row}
    overview:        Overview
    level:           u32     // Depth the next row is written at.
}

impl Report
{
    // Keeps a decoded mail attachment for extraction and returns whether it fit the bounds.
    mtd keepAttachment(name: string, data: [..] const u8)->bool
        where ends .attachments
    {
        if .attachments.count >= MailAttachmentLimit or data.count > MailAttachmentBytes - .attachmentBytes
        {
            return false
        }

        var kept: MailAttachment
        kept.name = String.from(name)
        kept.data.add(data)
        .attachments.add(#move kept)
        .attachmentBytes += data.count
        return true
    }

    // Opens a structure that every row added until the matching [[Report.endGroup]] sits under.
    mtd beginGroup(label: string, value: string = "", detail: string = "", offset = Swag.U64.Max, length = 0_u64, open = false)
        where ends .rows
    {
        with var row: Row
        {
            .kind   = .Group
            row.level  = me.level
            .label  = label
            .value  = value
            .detail = detail
            .offset = offset
            .length = length
            .open   = open
        }

        .rows.add(#move row)
        .level += 1
    }

    // Closes the structure the last unmatched [[Report.beginGroup]] opened.
    mtd endGroup()
    {
        Swag.assert(.level > 0, "a report closed a group it never opened")
        .level -= 1
    }

    // Adds one value and the byte range it was read from.
    //
    // The typed forms below format each value directly into its owning row, keeping numeric
    // formatting consistent across readers.
    mtd field(offset, length: u64, label, value: string, detail: string = "")
        where ends .rows
    {
        with var row: Row
        {
            .kind   = .Field
            row.level  = me.level
            .label  = label
            .value  = value
            .detail = detail
            .offset = offset
            .length = length
        }

        .rows.add(#move row)
    }

    // Adds a value read as a hexadecimal number as wide as the field that holds it.
    mtd hexField(offset, length: u64, label: string, value: u64, detail: string = "")
        where ends .rows
    {
        with var row: Row
        {
            .kind   = .Field
            row.level  = me.level
            .label  = label
            .value  = hexText(value, Math.clamp(length, 1_u64, 8) * 2)
            .detail = detail
            .offset = offset
            .length = length
        }

        .rows.add(#move row)
    }

    // Adds a value read as a plain count.
    mtd numField(offset, length: u64, label: string, value: u64, detail: string = "")
        where ends .rows
    {
        with var row: Row
        {
            .kind   = .Field
            row.level  = me.level
            .label  = label
            .value  = Format.toString("%", value)
            .detail = detail
            .offset = offset
            .length = length
        }

        .rows.add(#move row)
    }

    // Adds a size or an address, in the two readings either is always wanted in at once.
    mtd sizeField(offset, length: u64, label: string, value: u64, detail: string = "")
        where ends .rows
    {
        with var row: Row
        {
            .kind   = .Field
            row.level  = me.level
            .label  = label
            .value  = hexAndDecimalText(value, Math.clamp(length, 1_u64, 8) * 2)
            .detail = detail
            .offset = offset
            .length = length
        }

        .rows.add(#move row)
    }

    // Adds one value that no single byte range produced, such as a total or a computed address.
    mtd derived(label, value: string, detail: string = "")
        where ends .rows
    {
        with var row: Row
        {
            .kind   = .Field
            row.level  = me.level
            .label  = label
            .value  = value
            .detail = detail
        }

        .rows.add(#move row)
    }

    // Records what the file did not let the reader see, where the reader would have looked.
    mtd note(text: string)
        where ends .rows
    {
        with var row: Row
        {
            .kind  = .Note
            row.level = me.level
            .label = text
        }

        .rows.add(#move row)
    }

    // Records that a list was cut, so a short report is never mistaken for a short file.
    mtd listCut(shown, total: u64)
        where ends .rows
    {
        if total <= shown
        {
            return
        }

        let text = Format.toString(texts().rep_NotListed, total - shown)
        .note(text)
    }

    // Returns the innermost row whose byte range contains `offset`, or `Swag.U64.Max`.
    //
    // This is how a file offset becomes a place in the structure: groups carry the range they cover,
    // so an offset inside a section's payload lands on that section even though no field was ever
    // decoded there.
    mtd const rowAt(offset: u64)->u64
    {
        var best      = Swag.U64.Max
        var bestLevel = 0_u32
        var bestSpan  = Swag.U64.Max

        for row, index in .rows where row.offset != Swag.U64.Max and row.length
        {
            if offset < row.offset or offset - row.offset >= row.length
            {
                continue
            }

            if best != Swag.U64.Max and row.level < bestLevel
            {
                continue
            }

            if best != Swag.U64.Max and row.level == bestLevel and row.length >= bestSpan
            {
                continue
            }

            best      = index
            bestLevel = row.level
            bestSpan  = row.length
        }

        return best
    }

    // Returns the whole report as indented text, which is what a copy puts on the clipboard.
    mtd const toText()->String
    {
        var result: #returntype
        result.reserve(.rows.count * 48)

        for row in .rows
        {
            for _ in row.level
            {
                result += "    "
            }

            result += row.label
            if not row.value.isEmpty()
            {
                result += ": "
                result += row.value
            }

            if not row.detail.isEmpty()
            {
                result += "  "
                result += row.detail
            }

            if not row.storedName.isEmpty()
            {
                result += Format.toString("  [% %]", texts().rep_StoredName, row.storedName)
            }

            if row.offset != Swag.U64.Max
            {
                result += "  @"
                result += hexText(row.offset, 8)
            }

            result += "\n"
        }

        return result
    }
}

// One bit of a flags field and the name it carries.
struct FlagName
{
    bit:  u64
    name: string
}

// Returns `value` as a fixed-width hexadecimal number, in the `0x` form every offset is read in.
func hexText(value: u64, digits: u64)->String
{
    var text: Array!{u8}
    text.reserve(digits + 2)
    text.add('0'_u8)
    text.add('x'_u8)
    for index in digits
    {
        let nibble = cast(u8, ((value >> ((digits - 1 - index) * 4)) & 0xF))
        text.add(nibble < 10 ? '0'_u8 + nibble : 'A'_u8 + nibble - 10)
    }

    return cast(string, text.toSlice())
}

// Returns a value in the two readings a size or an address is always wanted in at once.
func hexAndDecimalText(value: u64, digits: u64)->String => Format.toString("% (%)", hexText(value, digits), value)

// Returns the names of every set bit of `value`, and the bits no name accounted for.
func flagsText(value: u64, names: [..] const FlagName)->String
{
    var result: #returntype
    var rest = value

    for name in names where value & name.bit
    {
        if not result.isEmpty()
        {
            result += " | "
        }

        result += name.name
        rest   &= ~name.bit
    }

    if rest
    {
        if not result.isEmpty()
        {
            result += " | "
        }

        result += hexText(rest, 8)
    }

    return result
}

// Returns the calendar time a 32-bit seconds-since-1970 stamp names.
func epochText(seconds: u64)->String
{
    if not seconds
    {
        return texts().ui_NotSet
    }

    // A stamp beyond the calendar the runtime spells is a reproducible-build cookie or a corrupt
    // field. Either way it is a number, and saying so beats printing a year in the far future.
    if seconds > 253_370_764_800
    {
        return texts().ui_NotDate
    }

    let epoch = Time.Timestamp.fromDateTime({1970, 1, 1})
    let stamp = Time.Timestamp.fromTicks(epoch.ticks + seconds * Time.TicksPerSecond)
    return Format.toString("% UTC", stamp.toDateTime().toString(.DateTimeIso))
}
