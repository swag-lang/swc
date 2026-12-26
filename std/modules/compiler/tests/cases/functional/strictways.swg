#global private

using Core

// Writes strict functions that take a view through one way and end what it shows through another one, and checks that the
// view is refused in each wrong one and in no right one.
//
// An object leads to the next one by a field, or by one of two fields of the same type. What a call gives is then a part of either.

const Support = #include("../../../../../../tests/strict/support/core.swg")

private const MaxDepth = 6_u32

private enum FieldKind: u8
{
    View       // `*T`, marked with `Swag.View`
    Owner      // `Own!{T}`
    List       // `Array!{T}`
    Inside     // `T`
}

// How a function names the object at the end of the chain.
private enum WayKind: u8
{
    Path     // From field to field
    Call     // By a call that gives this object
    Half     // By a call that gives an object on the way to it
}

private struct WaysWriter
{
    text:    String
    kind:    FieldKind
    isTwice: bool     // Two fields lead to the next object
    depth:   u32
    names:   u32
    ends:    Array!{u32}      // Where each function stops
    wrong:   Array!{bool}     // Whether it has to be refused
    group:   u32
}

private impl WaysWriter
{
    mtd const isView()->bool => .kind == .View

    mtd const typeName(level: u32)->String => Format.toString("L%_%", .group, level)

    // Returns the address of what `count` fields lead to.
    mtd const path(from: string, count: u32)->String
    {
        var text = String.from(from)
        for count
        {
            text.append(.kind == .Owner ? ".next.getMutable()" : .kind == .List ? ".next[0]" : ".next")
        }

        return .kind == .View or .kind == .Owner ? text : Format.toString("ref %", text)
    }

    mtd const field(level: u32)->String
    {
        let type = .typeName(level)
        switch .kind
        {
        case .View:   return Format.toString("*%", type)
        case .Owner:  return Format.toString("Own!{%}", type)
        case .List:   return Format.toString("Array!{%}", type)
        case .Inside: return type
        }
    }

    // Writes the types of a group and the calls that give one of their objects.
    mtd writeTypes()
    {
        .text.append(Format.toString("struct %\n{\n    items: Array!{u64}\n    #[Swag.View]\n    kept: maybe *Thing\n}\n\n", .typeName(0)))
        let mark = .isView() ? "    #[Swag.View]\n" : ""
        for i in .depth
        {
            let field = .field(i)
            .text.append(Format.toString("struct %\n{\n%    next: %\n", .typeName(i + 1), mark, field))
            if .isTwice
            {
                .text.append(Format.toString("%    more: %\n", mark, field))
            }

            .text.append("}\n\n")
        }

        let top  = .typeName(.depth)
        let half = .depth / 2
        .text.append(Format.toString("func call%(top: *%)->*%\n    where result from top => %\n\n", .group, top, .typeName(0), .path("top", .depth)))
        .text.append(Format.toString("func half%(top: *%)->*%\n    where result from top => %\n\n", .group, top, .typeName(half), .path("top", .depth - half)))
    }

    mtd const way(way: WayKind)->String
    {
        switch way
        {
        case .Path: return .plain(.path("top", .depth))
        case .Call: return Format.toString("call%(top)", .group)
        case .Half: return .plain(.path(Format.toString("half%(top)", .group), .depth / 2))
        }
    }

    // Returns the object of an address, for a field to be read from it.
    mtd const plain(address: string)->String => String.from(Utf8.startsWith(address, "ref ") ? address[4 until address.count] : address)

    // Starts a function, which receives the first object, or has it. `things` are declared before it, and so end after it.
    mtd writeStart(isLocal: bool, things = "")
    {
        .names += 1
        let top = .typeName(.depth)
        if not isLocal
        {
            .text.append(Format.toString("func work%(top: *%)\n{\n%", .names, top, things))
        }
        else if not .isView()
        {
            .text.append(Format.toString("func work%(object: #move %)\n{\n%    var first = #move object\n    let top   = ref first\n", .names, top, things))
        }
        else
        {
            .text.append(Format.toString("func work%()\n{\n%    var v0: % = {}\n", .names, things, .typeName(0)))
            for i in .depth
            {
                .text.append(Format.toString("    var v%: % = {ref v%", i + 1, .typeName(i + 1), i))
                .text.append(.isTwice ? Format.toString(", ref v%}\n", i) : String.from("}\n"))
            }

            .text.append(Format.toString("    let top = ref v%\n", .depth))
        }
    }

    mtd writeEnd(isWrong: bool)
    {
        .text.append("    discard deref view\n}\n\n")
        .ends.add(cast(u32, .text.length))
        .wrong.add(isWrong)
    }

    // Writes the functions of a group, a right one beside each wrong one.
    mtd writeGroup()
    {
        .writeTypes()
        for shown in WayKind
        {
            for other in WayKind
            {
                .writeRead(false, shown, other, true)
                .writeRead(false, shown, other, false)
                .writeRead(true, shown, other, true)
                .writeRead(true, shown, other, false)
                .writeStore(false, shown, other, true)
                .writeStore(false, shown, other, false)
                .writeStore(true, shown, other, true)
                .writeStore(true, shown, other, false)
            }
        }

        .group += 1
    }

    // Reads what one way finds after another way ended it.
    mtd writeRead(isLocal: bool, shown, ended: WayKind, isWrong: bool)
    {
        .writeStart(isLocal)
        .text.append("    var other: Array!{u64}\n")
        .text.append(Format.toString("    let view = ref %.items[0]\n", .way(shown)))
        .text.append(isWrong ? Format.toString("    %.items.clear()\n", .way(ended)) : String.from("    other.clear()\n"))
        .writeEnd(isWrong)
    }

    // Reads by one way what another way wrote.
    mtd writeStore(isLocal: bool, shown, stored: WayKind, isWrong: bool)
    {
        .writeStart(isLocal, "    var thing = Thing{}\n    var other = Thing{}\n")
        .text.append(Format.toString("    %.kept = ref thing\n", .way(stored)))
        .text.append(Format.toString("    let view = ref keptOf(%.kept).items[0]\n", .way(shown)))
        .text.append(Format.toString("    %.items.clear()\n", isWrong ? "thing" : "other"))
        .writeEnd(isWrong)
    }
}

#test
{
    for kind in FieldKind
    {
        var writer = WaysWriter{kind: kind}
        writer.text.append("#global #[Swag.StrictSafety]\nusing Core\n\nstruct Thing\n{\n    items: Array!{u64}\n}\n\nfunc keptOf(thing: maybe *Thing)->*Thing\n    where result from thing => unwrap thing\n\n")
        for depth in MaxDepth
        {
            writer.depth   = depth + 1
            writer.isTwice = false
            writer.writeGroup()
            writer.isTwice = true
            writer.writeGroup()
        }

        let sources = ParsedSources.from([writer.text.toString(), Swag.makeString(ref Support[0], Support.count)])
        discard lowerSources(sources.sources.toSlice())
        var isRefused: Array!{bool}
        isRefused.resize(writer.ends.count)
        for ref item in sources.units[0].diagnostics.items where item.severity == .Error
        {
            // Each function also lacks clauses, which is not the question here.
            Swag.require(Utf8.startsWith(item.id.name(), "strict_err_"))
            if item.id != .StrictErrEndedView
            {
                continue
            }

            var at = 0_u64
            while writer.ends[at] <= item.start
            {
                at += 1
            }

            isRefused[at] = true
        }

        var mistakes = 0_u32
        for isWrong, i in writer.wrong where isWrong != isRefused[i]
        {
            // A value of more than 64 addresses is a whole: what ends a part of it ends it all. This is the last group of these.
            if kind == .Inside and
               not isWrong and
               i >= writer.wrong.count - writer.wrong.count / (2 * MaxDepth)
            {
                continue
            }

            if mistakes < 3
            {
                Console.println(isWrong ? "accepted, and wrong:\n" : "refused, and right:\n", writer.text.toString()[i ? writer.ends[i - 1] : 0 until writer.ends[i]])
            }

            mistakes += 1
        }

        Swag.require(mistakes == 0)
    }
}
