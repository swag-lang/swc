#global internal
#global namespace Native

using Core

// Names a part of the file where the bytes of other languages go. Each one has the protection of its content.
enum LinkedPart: u8
{
    Constants
    Text
    Data
    Frames     // How to leave each function
}

const LinkedPartCount = 4_u64

// Names what a field of a linked part refers to.
enum LinkedTarget: u8
{
    Nothing     // The number zero
    Part        // A byte of a part
    Import      // The function or the variable of a library
    Slot        // The slot with the address of an import
    Image       // The first byte of the file
}

// Names how an address is written in its field.
enum LinkedForm: u8
{
    Address          // 64 bits
    Address4         // 32 bits, for a file that cannot move
    Distance         // 32 bits, from the field
    Distance8        // 64 bits, from the field
    Image4           // 32 bits, from the first byte of the file
    SectionIndex     // 16 bits, the number of the section of the place
}

struct LinkedPlace
{
    target: LinkedTarget
    part:   LinkedPart
    index:  u32     // Number of the import
    offset: u64
}

struct LinkedField
{
    part:   LinkedPart
    form:   LinkedForm
    offset: u32
    place:  LinkedPlace
    addend: s64
}

// Asks the loader to copy a variable of a library in the data, where the code of other languages reads it.
struct LinkedCopy
{
    import: u32
    offset: u32     // Place in the data
    size:   u64
}

// Refers to the record that tells how to leave a function.
struct LinkedFrame
{
    record:   u32     // Place in the frames
    function: u32     // Place in the text
}

// Holds the objects of other languages that a program takes from archives, once their symbols are resolved.
struct Linked
{
    parts:  [LinkedPartCount] Array!{u8}
    fields: Array!{LinkedField}
    copies: Array!{LinkedCopy}
    frames: Array!{LinkedFrame}

    // Place in the constants of what describes the variables of the threads, for Windows, or `NoValue`.
    threads: u32 = NoValue
}

// Symbol of the function that runs the constructors of the objects. The writer makes it.
const LinkedStart = "Swag.startLinked"

// Symbols of the ones that run the destructors, and that end the process after them. Linux only needs the first one, for a
// library.
const LinkedStop = "Swag.stopLinked"
const LinkedExit = "Swag.exitLinked"

// Alignment of each part, which no section can exceed.
const LinkedAlign = 64_u64

impl Linked
{
    mtd part(which: LinkedPart)->*Array!{u8} => ref .parts[cast(u8, which)]

    // Adds zeros up to a multiple of `size`, then `count` others, and returns the place of these.
    mtd room(which: LinkedPart, size, count: u64)->u32
    {
        let bytes = .part(which)
        let start = (bytes.count + size - 1) & ~(size - 1)
        bytes.resize(start + count)
        return cast(u32, start)
    }

    mtd add(part: LinkedPart, form: LinkedForm, offset: u32, place: LinkedPlace, addend = 0_s64)
        where ends .fields
    {
        .fields.add(LinkedField{part, form, offset, place, addend})
    }

    // Adds `code` to the text, then the four bytes of the distance to `place`, which end its last instruction.
    mtd addCode(code: [..] const u8, place: LinkedPlace)
        where ends .fields
    {
        let text = .part(.Text)
        text.add(code)
        text.addLittleEndian(0_u32)
        .add(.Text, .Distance, cast(u32, text.count - 4), place, -4)
    }

    // Returns how many fields the loader writes, those that only need the place of the file, then the others.
    mtd const loadedCount(isMoving: bool)->struct { moving, named: u64 }
    {
        var result: #returntype
        for ref it in .fields where it.form == .Address
        {
            if it.place.target == .Import
            {
                result.named += 1
            }
            else if isMoving and it.place.target != .Nothing
            {
                result.moving += 1
            }
        }

        result.named += .copies.count
        return result
    }
}

impl Program
{
    // Replaces the imports by `kept` and the ones of the linked objects. `moved` has the new number of each old one, and `slots`
    // the slot of each one that an archive defines, or `NoValue`.
    mtd linkImports(kept: #move Array!{Import}, moved, slots: [..] const u32, linked: *const Linked)
    {
        for ref it in .code.relocations where it.kind == .Import
        {
            let old = it.target
            if slots[old] != NoValue
            {
                it.kind   = .Linked
                it.target = slots[old]
            }
            else
            {
                it.target = moved[old]
            }
        }

        .imports = #move kept
        .imports.add(.added.toSlice())
        .linked = linked
    }
}

private const MemberHeaderSize = 60_u64     // Before each file of an archive

// Lists the files of an archive, which `ar` or `lib` wrote, or the file itself when it is a single object.
func membersOf(archive: *const NativeArchive)->Array!{NativeArchive} fail
{
    const Mark = "!<arch>\n"

    let bytes = archive.bytes
    var result: #returntype
    if bytes.count < Mark.count or cast(string, bytes[until Mark.count]) != Mark
    {
        result.add(NativeArchive{archive.name, bytes})
        return result
    }

    var long: [..] const u8 = []
    var at = cast(u64, Mark.count)
    while at + MemberHeaderSize <= bytes.count
    {
        let name = cast(string, bytes[at until at + 16])
        var size = 0_u64
        for digit in bytes[at + 48 until at + 58] where digit >= '0' and digit <= '9'
        {
            size = size * 10 + (digit - '0')
        }

        at += MemberHeaderSize
        if at + size > bytes.count
        {
            fail Errors.BadParameterError{Errors.mkString(Format.toString("the archive '%' ends inside a file", archive.name).toString())}
        }

        let content = bytes[at until at + size]
        if name[until 2] == "//"
        {
            long = content
        }
        else if name[0] == '/' and (name[1] < '0' or name[1] > '9')
        {
            // The names of the symbols: the objects have them too.
        }
        else
        {
            result.add(NativeArchive{memberName(name, long), content})
        }

        at += size + (size & 1)
    }

    return result
}

private func memberName(field: string, long: [..] const u8)->string
{
    var bytes = cast([..] const u8, field)
    if field[0] == '/'
    {
        var start = 0_u64
        for digit in bytes[1 until bytes.count] where digit >= '0' and digit <= '9'
        {
            start = start * 10 + (digit - '0')
        }

        bytes = start < long.count ? long[start until long.count] : []
    }

    var end = 0_u64
    while end < bytes.count and
          bytes[end] != '/' and
          bytes[end] != '\n' and
          bytes[end] != 0 and
          bytes[end] != ' '
    {
        end += 1
    }

    return cast(string, bytes[until end])
}

// Names what a linker looks for, with the member of an archive that has it.
struct ArchiveName
{
    text:   String
    member: u32
}

// Writes an archive, which a linker takes objects from by the symbols they define.
//
// Linux only has the first list of names. `file` is the name of each member.
func writeArchive(file: string, members: [..] const Array!{u8}, names: *Array!{ArchiveName}, format: NativeFormat)->Array!{u8}
{
    let isWindows = format == .Pe
    func fill(size: u64)->u64 => size + (size & 1)

    // A name of sixteen characters or more goes to a table of its own.
    let isLong   = file.count > 15
    var first, second, long: Array!{u8}
    var textSize = 0_u64
    for ref it in names
    {
        textSize += it.text.length + 1
    }

    let firstSize  = 4 + names.count * 4 + textSize
    let secondSize = 8 + members.count * 4 + names.count * 2 + textSize
    if isLong
    {
        long.add(cast([..] const u8, file))
        if isWindows
        {
            long.add(0_u8)
        }
        else
        {
            long.add([0x2F_u8, 0x0A])     // A slash, then a new line
        }
    }

    var places: Array!{u32}
    var place = 8 + MemberHeaderSize + fill(firstSize) + (isWindows ? MemberHeaderSize + fill(secondSize) : 0) + (isLong ? MemberHeaderSize + fill(long.count) : 0)
    for ref member in members
    {
        places.add(cast(u32, place))
        place += MemberHeaderSize + fill(member.count)
    }

    // The first list has the names in the order of the members, with the numbers of other machines.
    first.addLittleEndian(Math.nativeToBigEndian(cast(u32, names.count)))
    for ref it in names
    {
        first.addLittleEndian(Math.nativeToBigEndian(places[it.member]))
    }

    for ref it in names
    {
        first.add(cast([..] const u8, it.text))
        first.add(0_u8)
    }

    // The second one is sorted.
    names.sort(func(a, b) => Latin1.compare(cast([..] const u8, a.text), cast([..] const u8, b.text)))
    second.addLittleEndian(cast(u32, members.count))
    for at in places
    {
        second.addLittleEndian(at)
    }

    second.addLittleEndian(cast(u32, names.count))
    for ref it in names
    {
        second.addLittleEndian(cast(u16, it.member + 1))
    }

    for ref it in names
    {
        second.add(cast([..] const u8, it.text))
        second.add(0_u8)
    }

    var bytes: Array!{u8}
    bytes.add(cast([..] const u8, "!<arch>\n"))
    addMember(ref bytes, "/", first.toSlice())
    if isWindows
    {
        addMember(ref bytes, "/", second.toSlice())
    }

    if isLong
    {
        addMember(ref bytes, "//", long.toSlice())
    }

    for ref member in members
    {
        addMember(ref bytes, isLong ? "/0" : Format.toString("%/", file).toString(), member.toSlice())
    }

    return bytes
}

private func addMember(bytes: *Array!{u8}, name: string, content: [..] const u8)
{
    // Name, date, owner, group, mode and size, in columns, without anything that changes from one time to another.
    const Widths = [16_u64, 12, 6, 6, 8, 10]
    let size = Format.toString("%", content.count)
    for text, i in [name, "0", "", "", "0", size.toString()]
    {
        let end = bytes.count + Widths[i]
        bytes.add(cast([..] const u8, text))
        while bytes.count < end
        {
            bytes.add(' '_u8)
        }
    }

    bytes.add(cast([..] const u8, "`\n"))
    bytes.add(content)
    if content.count & 1
    {
        bytes.add('\n'_u8)
    }
}
