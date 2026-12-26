#global internal
#global namespace X64

using Core

// Holds a function written apart from the rest of the module, in one of its forms.
//
// It is followed by its lists, then by its code. Every place in it counts from the start of the function, the constants
// from its first request, and the trap sites from its first one, so that it means the same wherever it goes.
struct PieceHead
{
    key:      u64     // What it is made from, as in [[KeptPieces.keyOf]], or zero when only this module can use it
    sum:      u64     // Number made from everything after this record
    size:     u32     // Bytes of the piece, this record included, a multiple of 8
    codeSize: u32
    isOdd:    bool     // It starts 16 bytes after a multiple of 32, which changes the padding of its loops
    isOnly:   bool     // It has no such padding, so that it can start at any multiple of 16
    requests: u32
    fixups:   u32
    sites:    u32
    frames:   u32
    lines:    u32
    places:   u32
    farthest: s64     // Largest offset from the start of the data that had to be in it, and the least that was past its end:
    nearest:  s64     // see [[DataReach]]
}

// Shows the lists of a piece.
struct PieceView
{
    head:     *const PieceHead
    requests: [..] const PoolRequest
    fixups:   [..] const Fixup
    sites:    [..] const TrapSite
    frames:   [..] const Native.FrameRow
    lines:    [..] const Native.LineRow
    places:   [..] const s32
    code:     [..] const u8
}

impl PieceHead
{
    // Returns the number of bytes that the lists and the code take after the record.
    mtd const contentSize()->u64
    {
        return .requests * #sizeof(PoolRequest) +
               .fixups * #sizeof(Fixup) +
               .sites * #sizeof(TrapSite) +
               .frames * #sizeof(Native.FrameRow) +
               .lines * #sizeof(Native.LineRow) +
               .places * #sizeof(s32) +
               .codeSize
    }

    // Returns everything after the record.
    mtd const content()->[..] const u8 => Swag.makeSlice(cast([*] const u8, me) + #sizeof(PieceHead), .size - #sizeof(PieceHead))
}

impl PieceView
{
    // Shows the piece at an address.
    func of(head: *const PieceHead)->PieceView
    {
        var at = cast([*] const u8, head) + #sizeof(PieceHead)

        #[Swag.Macro]
        func take!{T}(count: u32)->[..] const T
        {
            let first = cast([*] const T, at)
            at += count * #sizeof(T)
            return Swag.makeSlice(first, count)
        }

        return {
            head: head,
            requests: take!{PoolRequest}(head.requests),
            fixups: take!{Fixup}(head.fixups),
            sites: take!{TrapSite}(head.sites),
            frames: take!{Native.FrameRow}(head.frames),
            lines: take!{Native.LineRow}(head.lines),
            places: take!{s32}(head.places),
            code: take!{u8}(head.codeSize)}
    }
}

// Tells how far an instruction reached from the start of the data of a program at a fixed address. An instruction only
// takes an index with such an offset when it is in the data, so that the size of the data can change the code.
struct DataReach
{
    farthest: s64 = Swag.S64.Min     // Largest offset that was in the data
    nearest:  s64 = Swag.S64.Max     // Least offset that was past its end
}

// Keeps the machine code of the functions of a program in a file, for those that are the same the next time.
//
// A piece only depends on the optimized code of its function, on how the functions that it calls receive their arguments,
// and on a few facts of the module. The number of a function or of a host function is not one of them: a piece names those
// by their number in [[PieceNames]]. The offsets in the data and the positions in the sources are.
#[Swag.NoCopy]
struct KeptPieces
{
    path:  string = ""     // The file, or nothing
    state: u64             // Changes with what makes the code of the same function another one: the compiler and its options
    made:  u64             // Pieces that the last module did not find there

    private
    {
        mapped:  Core.File.MappedFile
        region:  Core.File.MappedRegion
        entries: [..] const KeptPiece = []     // Content of the file, in the order of the keys
        bytes:   [..] const u8        = []
        writing: Swag.TaskGroup
        parts:   maybe *const Array!{CodePart} = null     // Content of the new file, until it is written
    }
}

// Numbers what a function names in the order of its code, so that these numbers do not depend on the other functions.
struct PieceNames
{
    functions: u32             // Number of functions of the module, the one that the host functions count from
    list:      Array!{u32}     // What has each number, for the functions of a part one after the other

    private
    {
        first:   u32             // Start of the last function in the list
        numbers: Array!{u32}     // For each function, then for each host function, its number plus one, or zero
    }
}

impl PieceNames
{
    mtd start(module: *const IrModule)
    {
        .functions = cast(u32, module.functions.count)
        .numbers.resize(module.functions.count + module.hosts.count)
    }

    // Forgets the functions of a part, once [[next]] has ended the last one.
    mtd clear()
    {
        .list.clear()
        .first = 0
    }

    // Starts the numbers of another function, and returns their start in the list.
    mtd next()->u32
    {
        for name in .list.toSlice()[.first until .list.count]
        {
            .numbers[name] = 0
        }

        .first = cast(u32, .list.count)
        return .first
    }

    mtd numberOf(name: u32)->u32
    {
        if .numbers[name] == 0
        {
            .list.add(name)
            .numbers[name] = cast(u32, .list.count) - .first
        }

        return .numbers[name] - 1
    }
}

// Tells where the file has the pieces of a function, which follow each other.
struct KeptPiece
{
    key:   u64
    place: u64     // From the end of the entries
}

private struct KeptHead
{
    mark:  u64
    state: u64
    sum:   u64     // Number made from the entries
    count: u64     // Number of them
    size:  u64     // Bytes of the file
}

private const KeptMark = 0x3130_4543_4549_5053_u64

// Returns where the value of the data that holds byte `offset` starts, plus one, or zero when it is not known.
//
// Two places in different values never overlap, which lets the code of a function move a load over a store.
private func startOfValue(module: *const IrModule, offset: u64)->u64
{
    let value = valueAt(module, offset)
    if value == 0
    {
        return 0
    }

    return (module.starts.isEmpty() ? module.variables[value - 1].offset : module.starts[value - 1]) + 1
}

impl KeptPieces
{
    // Returns the path of the file that goes with the one of the optimized code.
    func pathNextTo(path: string)->String => String.join(path, ".machine")

    // Reads the file. `emitter` tells what the code of every function depends on.
    mtd start(emitter: *const Emitter)
    {
        let abi = ref emitter.abi
        .state = mixHash(mixHash(.state, cast(u64, cast(u8, abi.kind)) << 32 | abi.reserved),
                         (emitter.asm.isFixed ? 1_u64 : 0) |
                         (emitter.trap != NoValue ? 2_u64 : 0) |
                         (emitter.module.trapped != NoValue ? 4_u64 : 0))
        .mapped = catch File.MappedFile.open(.path, .Read) { return; }
        .region = catch .mapped.mapAll() { return; }
        let bytes = .region.bytes()
        if bytes.count < #sizeof(KeptHead)
        {
            return
        }

        let head = cast(*const KeptHead, bytes.buffer)
        if head.mark != KeptMark or
           head.state != .state or
           head.size != bytes.count or
           head.count > (bytes.count - #sizeof(KeptHead)) / #sizeof(KeptPiece)
        {
            return
        }

        let end     = #sizeof(KeptHead) + head.count * #sizeof(KeptPiece)
        let entries = Swag.makeSlice(cast([*] const KeptPiece, bytes.buffer + #sizeof(KeptHead)), head.count)
        if hashItems(entries) == head.sum
        {
            .entries = entries
            .bytes   = bytes[end until bytes.count]
        }
    }

    // Returns a number made from what the code of function `index` depends on, or zero when it is not to be kept.
    //
    // `names` is left with the numbers of what the function names.
    mtd const keyOf(emitter: *const Emitter, index: u32, names: *PieceNames)->u64
    {
        // Loading the number of the first function has a shorter form.
        if index == 0
        {
            return 0
        }

        let module   = emitter.module
        let function = ref module.functions[index]
        discard names.numberOf(index)
        if emitter.trap != NoValue
        {
            discard names.numberOf(emitter.trap)
        }

        if module.trapped != NoValue
        {
            discard names.numberOf(module.trapped)
        }

        var hash = mixHash(faceOf(function), function.code.count)
        hash = mixHash(hash, hashItems(function.values.toSlice()))
        hash = mixHash(hash, hashItems(function.arguments.toSlice()))
        hash = mixHash(hash, hashItems(function.blocks.toSlice()))
        hash = mixHash(hash, function.slots.count << 32 | function.shown.count)
        for ref slot in function.slots
        {
            hash = mixHash(hash,
                           cast(u64, slot.size) << 32 |
                           slot.align << 2 |
                           (slot.isShown ? 1_u32 : 0) |
                           (slot.isCopy ? 2_u32 : 0))
        }

        for ref it in function.shown
        {
            hash = mixHash(hash, cast(u64, it.slot) << 32 | it.offset)
            hash = mixHash(hash, cast(u64, it.position) << 32 | it.last)
            hash = mixHash(hash, cast(u64, it.type) << 2 | (it.isIndirect ? 1_u32 : 0) | (it.isParameter ? 2_u32 : 0))
        }

        for ref inst in function.code
        {
            var a = inst.a
            switch inst.op
            {
            case .Call, .FuncAddress:
                hash = mixHash(hash, faceOf(ref module.functions[inst.a]))
                a    = names.numberOf(inst.a)

            case .CallHost, .HostAddress:
                let host = ref module.hosts[inst.a]
                hash = mixHash(hash, hashItems(host.params.toSlice()))
                hash = mixHash(hash,
                               cast(u64, host.returnType) << 24 |
                               cast(u64, host.words[0]) << 16 |
                               cast(u64, host.words[1]) << 8 |
                               (host.isIndirect ? 1_u32 : 0) |
                               (host.isWindows ? 2_u32 : 0))
                a = names.numberOf(names.functions + inst.a)

            case .GlobalAddress:
                hash = mixHash(hash, startOfValue(module, inst.imm))

            default:
                break
            }

            hash = mixHash(hash, cast(u64, inst.op) << 48 | cast(u64, inst.type) << 32 | inst.dst)
            hash = mixHash(hash, cast(u64, a) << 32 | inst.b)
            hash = mixHash(hash, cast(u64, inst.position) << 32 | inst.detail)
            hash = mixHash(hash, inst.imm)
        }

        return hash | 1
    }

    // Returns the pieces of the function with this key, or nothing.
    mtd const find(key: u64, dataSize: u64)->[..] const u8
    {
        var first = 0_u64
        var last  = .entries.count
        while first < last
        {
            let middle = (first + last) / 2
            if .entries[middle].key < key
            {
                first = middle + 1
            }
            else
            {
                last = middle
            }
        }

        if key == 0 or first == .entries.count or .entries[first].key != key
        {
            return []
        }

        // Nothing of a damaged file is used.
        let start = .entries[first].place
        var at    = start
        var isOdd: bool
        while true
        {
            if at > .bytes.count or .bytes.count - at < #sizeof(PieceHead)
            {
                return []
            }

            let head = cast(*const PieceHead, .bytes.buffer + at)
            if head.key != key or
               head.isOdd != isOdd or
               head.size > .bytes.count - at or
               #sizeof(PieceHead) + head.contentSize() > head.size or
               head.farthest > cast(s64, dataSize) or
               head.nearest <= cast(s64, dataSize) or
               Hash.xxHash64(head.content()) != head.sum
            {
                return []
            }

            at += head.size
            if head.isOnly or isOdd
            {
                return .bytes[start until at]
            }

            isOdd = true
        }
    }

    // Writes the pieces of a module in the file when enough of them changed, while the program goes on. [[finish]] waits for
    // the end, and the parts must stay as they are until then.
    mtd save(parts: *Array!{CodePart})
        where .parts keeps parts
        where ends .entries
    {
        // Every build writes the same functions again until then. The file takes about as long as two of them take for this
        // share of the code.
        const Share = 32_u64
        const Least = 0x4000_u64     // Bytes that take no time, in a small module
        var size, left: u64
        for ref part in parts
        {
            .made += part.written
            size  += part.room.code
            left  += part.size
        }

        if .entries.count != 0 and left < Math.max(size / Share, Least)
        {
            return
        }

        // Windows does not replace a file that something maps.
        if .entries.count != 0
        {
            for ref part in parts
            {
                part.copyKept()
            }
        }

        .entries = []
        .bytes   = []
        .region  = {}
        .mapped  = {}
        .parts   = parts
        .writing.spawn(func|me|() { me.write(); })
    }

    mtd finish() { .writing.wait() }

    private mtd write()
    {
        var entries: Array!{KeptPiece}
        var lists:   Array!{[..] const u8}
        var size = 0_u64

        // The entries come first, once all of them are known.
        lists.add(cast([..] const u8, .path))
        for ref part in unwrap .parts
        {
            for ref piece in part.pieces
            {
                let head = part.headOf(piece)
                if head.key != 0 and not head.isOdd
                {
                    entries.add({head.key, size + piece.place})
                }
            }

            lists.add(part.bytes.toSlice())
            size += part.bytes.count
        }

        entries.sort(func(a, b) => a.key <=> b.key)
        let list = entries.toSlice()
        let head = KeptHead{KeptMark, .state, hashItems(list), list.count, #sizeof(KeptHead) + list.count * #sizeof(KeptPiece) + size}
        var first: Array!{u8}
        first.add(Swag.makeSlice(cast([*] const u8, ref head), #sizeof(KeptHead)))
        first.add(Swag.makeSlice(cast([*] const u8, list.buffer), list.count * #sizeof(KeptPiece)))
        lists[0] = first.toSlice()
        Driver.writeCachedParts(.path, lists.toSlice())
    }
}

// Returns a number made from what the callers of a function, and its own code, can know of it without reading this code.
private func faceOf(function: *const IrFunction)->u64
{
    var flags = 0_u64
    let facts: [..] const bool = [
        function.isKept, function.isInlined, function.isOpening, function.findsContext, function.isReplaced,
        function.hasNewResult, function.isWindows, function.readsDigits, function.isStrictFloat]
    for flag in facts
    {
        flags = flags << 1 | (flag ? 1_u64 : 0)
    }

    var hash = mixHash(flags, cast(u64, function.returnType) | cast(u64, function.paramCount) << 32)
    hash = mixHash(hash, cast(u64, function.words[0]) | cast(u64, function.words[1]) << 8)
    hash = mixHash(hash, hashItems(function.carried))
    return mixHash(hash, hashItems(function.values.toSlice()[0 until function.paramCount]))
}
