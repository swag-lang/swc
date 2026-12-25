#global internal
#global namespace X64

using Core

// Holds the code of consecutive functions, written apart from the rest of the module.
//
// Joining the parts in order gives the same bytes as writing the functions one after the other.
struct CodePart
{
    code:     Array!{u8}
    fixups:   Array!{Fixup}
    requests: Array!{PoolRequest}
    sites:    Array!{TrapSite}
    map:      Native.CodeMap
    pieces:   Array!{CodePiece}
}

// Tells where one form of a function is in a part.
struct CodePiece
{
    function:   u32
    isOdd:      bool     // It starts 16 bytes after a multiple of 32, which changes the padding of its loops
    isOnly:     bool     // It has no such padding, so that it can start at any multiple of 16
    start, end: u32
    fixups:     u32     // End of its own elements in each array
    requests:   u32
    sites:      u32
    frames:     u32
    lines:      u32
    places:     u32
}

// Loops start at multiples of this.
private const LoopAlign = 32_u32

impl CodePart
{
    // Writes the functions from `first` to `last`, the end excluded, with an emitter of the calling thread.
    mtd build(emitter: *Emitter, first, last: u32)
    {
        emitter.asm.clear()
        emitter.map.clear()
        emitter.requests.clear()
        emitter.sites.clear()

        // No function starts at zero, as in a whole module.
        emitter.asm.need(LoopAlign)
        for LoopAlign
        {
            emitter.asm.byte(0xCC)
        }

        for function in first until last
        {
            emitter.prepare(function)
            let hasLoop = emitter.hasLoop()
            .addPiece(emitter, function, false, not hasLoop)
            if hasLoop
            {
                .addPiece(emitter, function, true, false)
            }
        }

        emitter.asm.finish()
        .code     = emitter.asm.code
        .fixups   = #move emitter.asm.fixups
        .requests = #move emitter.requests
        .sites    = #move emitter.sites
        .map      = #move emitter.map
    }

    private mtd addPiece(emitter: *Emitter, function: u32, isOdd, isOnly: bool)
    {
        let asm = ref emitter.asm
        asm.need(LoopAlign * 2)
        while (asm.size() + emitter.leadSize()) % LoopAlign != (isOdd ? LoopAlign / 2 : 0)
        {
            asm.byte(0xCC)
        }

        let start = asm.size()
        emitter.write()
        .pieces.add(CodePiece{
            function: function,
            isOdd: isOdd,
            isOnly: isOnly,
            start: start,
            end: asm.size(),
            fixups: cast(u32, asm.fixups.count),
            requests: cast(u32, emitter.requests.count),
            sites: cast(u32, emitter.sites.count),
            frames: cast(u32, emitter.map.frames.count),
            lines: cast(u32, emitter.map.lines.count),
            places: cast(u32, emitter.map.shownPlaces.count)})
    }

    // Adds the code at the end of the one of `emitter`, which holds the functions before.
    mtd const join(emitter: *Emitter)
    {
        var before: CodePiece
        var isOdd = false
        for piece in .pieces
        {
            // The two forms of a function follow each other, and one of them is added.
            if not piece.isOdd
            {
                emitter.alignFunction()
                isOdd = (emitter.asm.size() + emitter.leadSize()) % LoopAlign != 0
            }

            if piece.isOnly or piece.isOdd == isOdd
            {
                .joinPiece(emitter, before, piece)
            }

            before = piece
        }
    }

    // Adds one piece, whose elements in each array follow those of `before`.
    private mtd const joinPiece(emitter: *Emitter, before, piece: CodePiece)
    {
        let asm   = ref emitter.asm
        let start = asm.size()
        let shift = start - #wrap piece.start
        let size  = cast(u64, piece.end - piece.start)
        asm.need(size)
        Memory.copy(cast([*] u8, asm.at), .code.storage() + piece.start, size)
        asm.at += size
        emitter.functions[piece.function] = start + emitter.leadSize()
        emitter.sizes[piece.function]     = piece.end - piece.start - emitter.leadSize()

        // The pool keeps what it would hold if the functions were written one after the other.
        var offsets: Array!{s32}
        offsets.reserve(piece.requests - before.requests)
        for i in before.requests until piece.requests
        {
            let item = ref .requests[i]
            offsets.add(item.count == 1 ? emitter.poolOffset(item.parts[0]) : emitter.poolOffset(item.parts))
        }

        let firstSite = cast(u32, emitter.sites.count) - #wrap before.sites
        emitter.sites.add(.sites.toSlice()[before.sites until piece.sites])
        asm.fixups.reserve(asm.fixups.count + piece.fixups - before.fixups)
        for i in before.fixups until piece.fixups
        {
            var fixup = .fixups[i]
            fixup.at += #wrap shift
            if fixup.kind == .Site
            {
                let field = cast(*u32, asm.start() + fixup.at)
                deref field = deref field + #wrap firstSite
                continue
            }

            asm.fixups.add(fixup)
            if fixup.kind == .FixedCode
            {
                let field = cast(*u32, asm.start() + fixup.at)
                deref field = deref field + #wrap shift
                continue
            }

            if fixup.kind != .Pool
            {
                continue
            }

            // The masks at the start of the pool have their final place.
            let field = cast(*u32, asm.start() + fixup.at)
            let place = deref field
            if place >= RequestSize
            {
                let request = place / RequestSize - 1 - before.requests
                deref field = cast(u32, offsets[request]) + place % RequestSize
            }
        }

        for i in before.frames until piece.frames
        {
            var row = .map.frames[i]
            row.at += #wrap shift
            emitter.map.addFrame(row)
        }

        for i in before.lines until piece.lines
        {
            var row = .map.lines[i]
            row.at += #wrap shift
            emitter.map.lines.add(row)
        }

        for i in before.places until piece.places
        {
            emitter.map.shownPlaces.add(.map.shownPlaces[i])
        }
    }
}

// Writes every function in order.
//
// The code of a function is cut in parts that threads write, then joined.
func emitFunctions(emitter: *Emitter, workers: u32)
    where ends emitter
{
    // Instructions of a part: enough to be worth a turn of a thread.
    const PartSize = 2000_u64

    let module = emitter.module
    var bounds: Array!{u32}
    var size   = PartSize
    for ref function, i in module.functions
    {
        if size >= PartSize
        {
            bounds.add(cast(u32, i))
            size = 0
        }

        size += function.code.count
    }

    let threads = workers ? workers : Hardware.processorCount()
    if threads < 2 or bounds.count < 2
    {
        for i in cast(u32, module.functions.count)
        {
            emitter.emit(i)
        }

        return
    }

    bounds.add(cast(u32, module.functions.count))
    var parts: Array!{CodePart}
    parts.resize(bounds.count - 1)
    var next: Swag.AtomicValue!{u64}
    Driver.forEachIndex(threads, threads, func|ref parts, ref bounds, ref next, emitter|(_: u64)
    {
        var writer = Emitter{module: emitter.module, abi: emitter.abi, isNative: emitter.isNative, hasPlaces: emitter.hasPlaces, isPart: true, isOpen: emitter.isOpen,
                             checkStack: emitter.checkStack, trap: emitter.trap, split: emitter.split}
        writer.asm.isFixed = emitter.asm.isFixed
        writer.functions.resize(emitter.module.functions.count)
        writer.sizes.resize(emitter.module.functions.count)
        for
        {
            let index = next.add(1)
            if index >= parts.count
            {
                break
            }

            parts[index].build(ref writer, bounds[index], bounds[index + 1])
        }
    })

    for ref part in parts
    {
        part.join(emitter)
    }
}
