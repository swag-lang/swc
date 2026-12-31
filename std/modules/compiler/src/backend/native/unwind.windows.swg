#global #[Swag.StrictSafety]
#global internal
#global namespace Pe

using Core

// Tells how to leave one function, as the x64 convention of Windows wants it.
struct UnwindEntry
{
    start: u32     // Offsets in the code
    end:   u32
    info:  u32     // Offset of the description of the frame in [[UnwindTable.bytes]]
}

// Tells how to leave each function that changes the stack or saves a register. The system knows what to do
// with the others.
struct UnwindTable
{
    bytes:   Array!{u8}     // Descriptions of the frames, each one on four bytes
    entries: Array!{UnwindEntry}     // In the order of the code
}

// Names what an instruction of a prologue does.
private enum UnwindOp: u8
{
    Push       = 0     // Saves a register at the bottom of the stack
    AllocLarge = 1     // Moves the stack pointer by the size in the next one or two words
    AllocSmall = 2     // Moves the stack pointer by up to 128 bytes
    SetFrame   = 3     // Copies the stack pointer to the frame register
    SaveXmm    = 8     // Saves a vector register, at the place in the next word
    SaveXmmFar = 9     // The same, with two words for the place
}

// The place of an instruction in its prologue has 8 bits.
private const MaxPrologue = 255_u32

// Describes the frame of every function of `code`, its entry included.
func buildUnwind(code: *const Native.Code)->UnwindTable
{
    var table: #returntype
    var known: HashTable!{u64, u32}     // Place of a description by its content, the ones with one word only
    var next:  u64
    if code.trap.size
    {
        table.addFunction(ref known, code, code.trap, ref next)
    }

    for range in code.functions
    {
        table.addFunction(ref known, code, range, ref next)
    }

    if code.start.size
    {
        table.addFunction(ref known, code, code.start, ref next)
    }

    return table
}

private impl UnwindTable
{
    // Adds a function, whose rows are among those from `next` on.
    mtd addFunction(known: *HashTable!{u64, u32}, code: *const Native.Code, range: Native.Range, next: *u64)
    {
        let rows     = ref code.map.frames
        var words: Array!{u16}     // In the order of the prologue, the operands of an instruction before it
        var size:  u32             // Length of the prologue
        var offset   = 8_s32
        var isInside = true
        var frame: u8
        while deref next < rows.count and rows[deref next].at < range.start + range.size
        {
            let row = rows[deref next]
            deref next += 1

            if row.at < range.start or not isInside
            {
                continue
            }

            // The first row that takes something off the stack is that of an epilogue, which the system reads
            // from the instructions.
            let isVector = row.saved != X64.NoReg and row.saved >= X64.FirstXmm
            if not isVector and row.offset < offset
            {
                isInside = false
                continue
            }

            let at    = row.at - range.start
            let count = words.count
            if isVector
            {
                addPlace(ref words, at, cast(u32, row.offset) / 16, row.saved - X64.FirstXmm)
            }
            else if row.saved != X64.NoReg
            {
                words.add(word(at, .Push, row.saved))
            }
            else if row.base != X64.Rsp
            {
                words.add(word(at, .SetFrame, 0))
                frame = row.base
            }
            else if row.offset > offset
            {
                addMove(ref words, at, cast(u32, row.offset - offset))
            }

            if words.count != count
            {
                size = at
            }

            offset = isVector ? offset : row.offset
        }

        if words.isEmpty()
        {
            return
        }

        Swag.assert(size <= MaxPrologue and words.count <= MaxPrologue)
        .entries.add(UnwindEntry{range.start, range.start + range.size, .addInfo(known, ref words, size, frame)})
    }

    // Writes the description of a frame, or finds the same one.
    mtd addInfo(known: *HashTable!{u64, u32}, words: *const Array!{u16}, size: u32, frame: u8)->u32
    {
        const Version = 1_u8

        // Many functions save the same few registers.
        var key = 0_u64
        if words.count <= 2 and frame == 0
        {
            key = cast(u64, size) << 40 |
                  words.count << 32 |
                  cast(u64, words[0]) << 16 |
                  (words.count > 1 ? words[1] : 0_u16)
            let same = known.tryFind(key)
            if same
            {
                return same.value
            }
        }

        let place = cast(u32, .bytes.count)
        .bytes.add([Version, cast(u8, size), cast(u8, words.count), frame])
        for i in words.count
        {
            .bytes.addLittleEndian(words[words.count - 1 - i])
        }

        if words.count & 1
        {
            .bytes.addLittleEndian(0_u16)
        }

        if key != 0
        {
            known.add(key, place)
        }

        return place
    }
}

private func word(at: u32, op: UnwindOp, info: u8)->u16
{
    Swag.assert(at <= MaxPrologue)
    return cast(u16, at | cast(u32, op) << 8 | cast(u32, info) << 12)
}

// Adds the operands of an instruction, which are read after it, so that they come first here.
private func addOperand(words: *Array!{u16}, value: u32, isWide: bool)
{
    if isWide
    {
        words.add(cast(u16, value >> 16))
    }

    words.add(cast(u16, value & 0xFFFF))
}

private func addMove(words: *Array!{u16}, at, size: u32)
{
    if size <= 128
    {
        words.add(word(at, .AllocSmall, cast(u8, size / 8 - 1)))
        return
    }

    let isWide = size / 8 > Swag.U16.Max
    addOperand(words, isWide ? size : size / 8, isWide)
    words.add(word(at, .AllocLarge, isWide ? 1 : 0))
}

private func addPlace(words: *Array!{u16}, at, place: u32, reg: u8)
{
    let isWide = place > Swag.U16.Max
    addOperand(words, isWide ? place * 16 : place, isWide)
    words.add(word(at, isWide ? .SaveXmmFar : .SaveXmm, reg))
}
