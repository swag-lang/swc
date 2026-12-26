#global internal
#global namespace X64

using Core

// Holds the code of consecutive functions, written apart from the rest of the module.
//
// Joining the parts in order gives the same bytes as writing the functions one after the other.
struct CodePart
{
    pieces:  Array!{CodePiece}
    bytes:   Array!{u8}      // Those that were written here
    written: u32             // Number of them,
    size:    u64             // and of the bytes of their code
    room:    PartRoom        // What joining it takes
    names:   Array!{u32}     // What the numbers of the functions and of the host functions stand for, when pieces are kept
}

// Counts what pieces add to an emitter, up to the padding of some loops.
struct PartRoom
{
    code:   u64
    fixups: u64
    frames: u64
    lines:  u64
}

impl PartRoom
{
    mtd add(other: *const PartRoom)
    {
        .code   += other.code
        .fixups += other.fixups
        .frames += other.frames
        .lines  += other.lines
    }

    // Makes this room, so that nothing moves while the pieces come.
    mtd const reserve(emitter: *Emitter)
    {
        emitter.asm.need(.code)
        emitter.asm.fixups.reserve(emitter.asm.fixups.count + .fixups)
        emitter.map.frames.reserve(emitter.map.frames.count + .frames)
        emitter.map.lines.reserve(emitter.map.lines.count + .lines)
    }
}

// Tells where one form of a function is.
struct CodePiece
{
    function:  u32
    firstName: u32     // Start of its numbers in `names`
    place:     u64     // Its [[PieceHead]] in the bytes of the part, without `kept`
    kept:      maybe *const PieceHead = null     // The one of the file
}

// Loops start at multiples of this.
private const LoopAlign = 32_u32

impl CodePart
{
    // Writes the functions from `first` to `last`, the end excluded, with an emitter of the calling thread.
    //
    // Those that `kept` has are taken from there.
    mtd build(emitter: *Emitter, first, last: u32, kept: maybe *const KeptPieces, names: *PieceNames)
    {
        names.clear()
        for function in first until last
        {
            var piece = CodePiece{function: function, firstName: names.next()}
            let key   = kept != null ? kept.keyOf(emitter, function, names) : 0_u64
            if kept != null and .take(kept.find(key, emitter.module.data.count), piece)
            {
                continue
            }

            emitter.prepare(function)
            let hasLoop = emitter.hasLoop()
            .addPiece(emitter, {key: key, isOnly: not hasLoop}, piece, kept != null ? names : null)
            if hasLoop
            {
                .addPiece(emitter, {key: key, isOdd: true}, piece, kept != null ? names : null)
            }
        }

        discard names.next()
        .names = names.list
        for ref piece in .pieces
        {
            // One form of each function is joined, and the two only differ by the padding of their loops.
            let head = .headOf(piece)
            if not head.isOdd
            {
                .room.add(PartRoom{head.codeSize + LoopAlign, head.fixups, head.frames, head.lines})
            }
        }
    }

    // Adds the pieces that a file has for a function, and returns false when there are none.
    private mtd take(bytes: [..] const u8, model: CodePiece)->bool
    {
        var at = 0_u64
        while at < bytes.count
        {
            var piece = model
            let head  = cast(*const PieceHead, bytes.buffer + at)
            piece.kept = head
            .pieces.add(piece)
            at += head.size
        }

        return bytes.count != 0
    }

    // Writes one form of the function that the emitter prepared.
    private mtd addPiece(emitter: *Emitter, model: PieceHead, piece: CodePiece, names: maybe *PieceNames)
    {
        // No function starts at zero, as in a whole module.
        let asm = ref emitter.asm
        asm.clear()
        asm.need(LoopAlign * 4)
        for LoopAlign
        {
            asm.byte(0xCC)
        }

        while (asm.size() + emitter.leadSize()) % LoopAlign != (model.isOdd ? LoopAlign / 2 : 0)
        {
            asm.byte(0xCC)
        }

        emitter.map.clear()
        emitter.requests.clear()
        emitter.sites.clear()
        let start = asm.size()
        emitter.write()
        asm.finish()

        // Every place counts from the start of the piece.
        for ref row in emitter.map.frames
        {
            row.at -= start
        }

        for ref row in emitter.map.lines
        {
            row.at -= start
        }

        for ref fixup in asm.fixups
        {
            if fixup.kind == .FixedCode
            {
                let field = cast(*u32, asm.start() + fixup.at)
                deref field = deref field - start
            }
            else if names != null and (fixup.kind == .Function or fixup.kind == .Stub)
            {
                fixup.target = names.numberOf(fixup.target)
            }
            else if names != null and fixup.kind == .Host
            {
                fixup.target = names.numberOf(names.functions + fixup.target)
            }

            fixup.at -= start
        }

        let code = asm.code.toSlice()[start until asm.code.count]
        var head = model
        head.requests = cast(u32, emitter.requests.count)
        head.fixups   = cast(u32, asm.fixups.count)
        head.sites    = cast(u32, emitter.sites.count)
        head.frames   = cast(u32, emitter.map.frames.count)
        head.lines    = cast(u32, emitter.map.lines.count)
        head.places   = cast(u32, emitter.map.shownPlaces.count)
        head.codeSize = cast(u32, code.count)
        head.farthest = emitter.dataReach.farthest
        head.nearest  = emitter.dataReach.nearest
        let first = .bytes.count
        head.size = cast(u32, Memory.align(#sizeof(PieceHead) + head.contentSize(), 8))
        .addBytes([head])
        .addBytes(emitter.requests.toSlice())
        .addBytes(asm.fixups.toSlice())
        .addBytes(emitter.sites.toSlice())
        .addBytes(emitter.map.frames.toSlice())
        .addBytes(emitter.map.lines.toSlice())
        .addBytes(emitter.map.shownPlaces.toSlice())
        .addBytes(code)
        .bytes.resize(first + head.size)
        if head.key != 0
        {
            let made = cast(*PieceHead, .bytes.storage() + first)
            made.sum = Hash.xxHash64(made.content())
        }

        var added = piece
        added.place = first
        .written    += 1
        .size       += head.codeSize
        .pieces.add(added)
    }

    // Copies here the pieces that come from the file.
    mtd copyKept()
    {
        for ref piece in .pieces where piece.kept != null
        {
            let head = piece.kept
            piece.place = .bytes.count
            piece.kept  = null
            .bytes.add(Swag.makeSlice(cast([*] const u8, head), head.size))
        }
    }

    private mtd addBytes!{T}(items: [..] const T)
        where ends .bytes => .bytes.add(Swag.makeSlice(cast([*] const u8, items.buffer), items.count * #sizeof(T)))

    // Returns a piece as it is in a file.
    mtd const headOf(piece: *const CodePiece)->*const PieceHead
    {
        return piece.kept orelse cast(*const PieceHead, .bytes.storage() + piece.place)
    }

    // Adds the code at the end of the one of `emitter`, which holds the functions before.
    mtd const join(emitter: *Emitter)
    {
        var isOdd = false
        for ref piece in .pieces
        {
            // The two forms of a function follow each other, and one of them is added.
            let head = .headOf(piece)
            if not head.isOdd
            {
                emitter.alignFunction()
                isOdd = (emitter.asm.size() + emitter.leadSize()) % LoopAlign != 0
            }

            if head.isOnly or head.isOdd == isOdd
            {
                .joinPiece(emitter, piece, PieceView.of(head))
            }
        }
    }

    private mtd const joinPiece(emitter: *Emitter, piece: *const CodePiece, view: PieceView)
    {
        let asm   = ref emitter.asm
        let start = asm.size()
        asm.need(view.code.count)
        Memory.copy(cast([*] u8, asm.at), view.code.buffer, view.code.count)
        asm.at += view.code.count
        emitter.functions[piece.function] = start + emitter.leadSize()
        emitter.sizes[piece.function]     = cast(u32, view.code.count) - emitter.leadSize()

        // The pool keeps what it would hold if the functions were written one after the other.
        var offsets: Array!{s32}
        offsets.reserve(view.requests.count)
        for ref item in view.requests
        {
            offsets.add(item.count == 1 ? emitter.poolOffset(item.parts[0]) : emitter.poolOffset(item.parts))
        }

        let firstSite = cast(u32, emitter.sites.count)
        for ref site in view.sites
        {
            var added: TrapSite = site
            added.function = piece.function
            emitter.sites.add(added)
        }

        for ref it in view.fixups
        {
            var fixup: Fixup = it
            fixup.at += start
            let field = cast(*u32, asm.start() + fixup.at)
            switch fixup.kind
            {
            case .Site:
                deref field = deref field + firstSite
                continue

            case .Caller:
                deref field = piece.function
                continue

            case .FixedCode:
                deref field = deref field + start

            case .Function, .Stub:
                fixup.target = .names.isEmpty() ? fixup.target : .names[piece.firstName + fixup.target]

            case .Host:
                fixup.target = .names.isEmpty() ? fixup.target : .names[piece.firstName + fixup.target] - cast(u32, emitter.module.functions.count)

            case .Pool:

                // The masks at the start of the pool have their final place.
                let place = deref field
                if place >= RequestSize
                {
                    deref field = cast(u32, offsets[place / RequestSize - 1]) + place % RequestSize
                }

            default:
                break
            }

            asm.fixups.add(fixup)
        }

        for ref it in view.frames
        {
            var row: Native.FrameRow = it
            row.at += start
            emitter.map.addFrame(row)
        }

        for ref it in view.lines
        {
            var row: Native.LineRow = it
            row.at += start
            emitter.map.lines.add(row)
        }

        emitter.map.shownPlaces.add(view.places)
    }
}

// Writes every function in order.
//
// The code of a function is cut in parts that threads write, then joined. `kept` has the one of the last time.
func emitFunctions(emitter: *Emitter, workers: u32, kept: maybe *KeptPieces = null)
    where ends emitter
{
    // Instructions of a part: enough to be worth a turn of a thread.
    const PartInstructions = 2000_u64

    let module = emitter.module
    var bounds: Array!{u32}
    var size   = PartInstructions
    for ref function, i in module.functions
    {
        if size >= PartInstructions
        {
            bounds.add(cast(u32, i))
            size = 0
        }

        size += function.code.count
    }

    let threads = workers ? workers : Hardware.processorCount()
    if kept == null and (threads < 2 or bounds.count < 2)
    {
        for i in cast(u32, module.functions.count)
        {
            emitter.emit(i)
        }

        return
    }

    if kept != null
    {
        kept.start(emitter)
    }

    bounds.add(cast(u32, module.functions.count))
    var parts: Array!{CodePart}
    parts.resize(bounds.count - 1)
    var next: Swag.AtomicValue!{u64}
    Driver.forEachIndex(threads, threads, func|ref parts, ref bounds, ref next, emitter, kept|(_: u64)
    {
        var writer = Emitter{module: emitter.module, abi: emitter.abi, isNative: emitter.isNative, hasPlaces: emitter.hasPlaces, isPart: true, isOpen: emitter.isOpen,
                             checkStack: emitter.checkStack, trap: emitter.trap, split: emitter.split}
        writer.asm.isFixed = emitter.asm.isFixed
        writer.functions.resize(emitter.module.functions.count)
        writer.sizes.resize(emitter.module.functions.count)
        var names: PieceNames
        if kept != null
        {
            names.start(emitter.module)
        }

        for
        {
            let index = next.add(1)
            if index >= parts.count
            {
                break
            }

            parts[index].build(ref writer, bounds[index], bounds[index + 1], kept, ref names)
        }
    })

    if kept != null
    {
        kept.save(ref parts)
    }

    var room: PartRoom
    for ref part in parts
    {
        room.add(ref part.room)
    }

    room.reserve(emitter)
    for ref part in parts
    {
        part.join(emitter)
    }

    if kept != null
    {
        kept.finish()
    }
}
