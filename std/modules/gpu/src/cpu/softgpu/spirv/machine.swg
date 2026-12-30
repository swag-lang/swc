#global namespace SoftGpu.Spirv

using Swag, Core

// Maximum depth of nested function calls of an invocation.
const MaxCallDepth = 64

// A resolved descriptor buffer of the run in progress.
struct BufSlot
{
    base: maybe [*] u8
    size: u64
}

// The state of one shader invocation.
struct Lane
{
    mem:       Array!{u32}     // Constants, values and variables of the invocation.
    pc:        u32             // Position of the next instruction.
    sp:        u32             // Depth of the call stack.
    done:      bool            // The entry function returned.
    blocked:   bool            // Waiting at a synchronization instruction.
    helper:    bool            // Executes without effects on memory and outputs.
    discarded: bool
    parked:    bool     // Waiting while the lanes of another iteration or call execute, see subgroups.swg.
    retPc:     [MaxCallDepth] u32
    retDst:    [MaxCallDepth] u32

    // States of the ray queries, kept from one run to the next, and how many the invocation initialized.
    queries:    Array!{SoftGpu.Ray.Query}
    queryCount: u32

    // Only the checks of a checked module read what follows.
    invocation: [3] u32         // Names the invocation in a fault.
    unset:      Array!{u32}     // The bits of `mem` that hold no value.
    site:       u32             // Site of the last instruction executed.
    killed:     bool            // Ended by a kill, not by a return.
}

impl Lane
{
    // Returns whether the lane waits at the synchronization instruction `place`.
    #[Swag.Inline]
    mtd const waitsAt(place: u32)->bool => .blocked and .pc == place
}

// What a derivative instruction computes: the difference along an axis of the screen, or the sum of the
// magnitudes of both.
#[Swag.Incomplete]
enum Derivative: u32
{
    FineX
    FineY
    FineWidth
    CoarseX
    CoarseY
    CoarseWidth
}

// Returns the invocation memory whose address a lane group recorded.
#[Swag.Inline]
func groupPtr(address: u64)->[*] u32 => cast([*] u32, cast(*void, address))

// Reinterprets a block of words as floats.
#[Swag.Inline]
func asF32(words: [*] u32)->[*] f32 => cast([*] f32, cast(*void, words))

// Reinterprets a block of words as signed integers.
#[Swag.Inline]
func asS32(words: [*] u32)->[*] s32 => cast([*] s32, cast(*void, words))

// Reinterprets the bytes of a buffer as words, at any alignment.
#[Swag.Inline]
func asWords(bytes: [*] u8)->[*] u32 => cast([*] u32, cast(*void, bytes))

// Copies the words of a value between two places that do not overlap. Most values have one to four
// words, for which a call costs more than the copy.
#[Swag.Inline]
func copyWords(dst, src: [*] u32, words: u32)
{
    if words == 1
    {
        dst[0] = src[0]
        return
    }

    if words > 8
    {
        Memory.copy(dst, src, cast(u64, words) * 4)
        return
    }

    for i in words
    {
        dst[i] = src[i]
    }
}

// The next functions stay out of `Machine.exec` on purpose. The compiler keeps the float and vector
// constants of the whole loop in registers, and saves all of them around every call of every other
// instruction.

// Executes an `Ins.FToS` instruction. Values outside the range saturate, and a NaN gives zero.
#[Swag.NoInline, Swag.Safety(.All, false)]
func convertToSigned(mem, rec: [*] u32)
{
    let source = asF32(mem) + rec[2]
    let target = asS32(mem) + rec[1]
    for i in rec[3]
    {
        let f = source[i]
        var r = 0_s32
        if f >= 2147483648.0
        {
            r = 0x7FFF_FFFF
        }
        else if f <= -2147483648.0
        {
            r = -2147483648
        }
        else if not Math.isNaN(f)
        {
            r = cast(s32, f)
        }

        target[i] = r
    }
}

// Executes an `Ins.FToU` instruction. Values outside the range saturate, and a NaN gives zero.
#[Swag.NoInline, Swag.Safety(.All, false)]
func convertToUnsigned(mem, rec: [*] u32)
{
    let source = asF32(mem) + rec[2]
    let target = mem + rec[1]
    for i in rec[3]
    {
        let f = source[i]
        var r = 0_u32
        if f >= 4294967296.0
        {
            r = 0xFFFF_FFFF
        }
        else if f > 0.0
        {
            r = cast(u32, f)
        }

        target[i] = r
    }
}

// Executes an `Ins.Unset` instruction.
#[Swag.NoInline, Swag.Safety(.All, false)]
func markUnset(lane: *Lane, rec: [*] u32)
{
    fillUnset(lane.unset.storage() + rec[1], rec[2], NoValue)
}

// Executes the decoded instructions of the invocations of a run, and owns their scratch memory.
struct Machine
{
    lanes:     Array!{Lane}
    laneCount: u32
    shared:    Array!{u32}         // Workgroup memory.
    bufs:      Array!{BufSlot}     // Descriptor buffers resolved by this run.
    cacheKey:  [256] u64           // Resolved descriptor of each cache entry, plus one.
    cacheSlot: [256] u32
    cacheGen:  u64
    pushBase:  maybe [*] u8
    pushSize:  u64
    retired:   u64     // Instructions executed by every run so far.
    tmp:       Array!{u32}
    sink:      u32         // Target of the stores that are dropped.
    sink64:    [2] u32     // Target of the 64-bit atomics that are dropped.
    quad:      bool        // The lanes are a 2 by 2 quad: derivatives are defined.
    // `exec` keeps these as addresses because the published compilers miscompile a local
    // `[4] [*] u32`. Make it that local again once the published compilers are rebuilt.
    groupMem:   [GroupSize] u64     // Invocation memory of the lanes that run together.
    groupUnset: [GroupSize] u64     // Their masks, in a checked module.
    meeting:    u32                 // Where the paths of the lanes that `exec` left apart meet again.
    unordered:  bool                // The lanes stop at what they must run in order, see lockstep.swg.

    // What a fragment shader that interpolates its inputs itself needs, see interpolation.swg.
    interpolator: maybe IInterpolator
    entry:        maybe *const EntryPoint

    // The buffers that the run reached by device address, see physical.swg.
    ranges:  Array!{AddressRange}
    nowhere: u32 = NoValue     // Slot of a buffer of no bytes, for an address that no buffer holds.

    // Only for a checked module, see checks.swg.
    faults:      Array!{Fault}
    stage:       Stage
    sharedUnset: Array!{u32}     // The bits of `shared` that hold no value.
    tmpUnset:    Array!{u32}

    mesh: MeshState     // What the workgroup of a task or mesh shader declared, see mesh.swg.
}

impl Machine
{
    // Prepares a run of `count` invocations of `mod`.
    mtd begin(mod: *const Module, bindings: IBindings, count: u32, quad: bool)
    {
        .quad      = quad
        .cacheGen  += 1
        .laneCount = count
        .ranges.clear()
        .nowhere = NoValue
        let push = bindings.pushConstants()
        .pushBase = cast #unconst(maybe [*] u8, push.buffer)
        .pushSize = push.count

        // The slots below the variable count belong to the buffers that are not arrays.
        let resources = mod.resources.count
        .bufs.resize(resources)
        for i in resources
        {
            let res = ref mod.resources[i]
            if res.kind == .Buffer and not res.arrayed
            {
                let bytes = bindings.bufferBytes(res.set, res.binding, 0)
                .bufs[i] = {cast #unconst(maybe [*] u8, bytes.buffer), bytes.count}
            }
            else
            {
                .bufs[i] = {null, 0}
            }
        }

        if .lanes.count < count
        {
            .lanes.resize(count)
        }

        .shared.resize(mod.sharedWords)
        if mod.sharedWords > 0
        {
            Memory.clear(.shared.storage(), cast(u64, mod.sharedWords) * 4)
        }

        .tmp.resize(mod.scratchWords)
        if mod.checked
        {
            .sharedUnset.resize(mod.sharedWords)
            .tmpUnset.resize(mod.scratchWords)
        }
    }

    // Gives a lane its initial memory and positions it at the start of an entry function.
    mtd start(mod: *const Module, lane: *Lane, entry: u32)
        where ends lane.mem
        where ends lane.unset
    {
        .resetMemory(mod, lane)
        lane.pc         = mod.functions[entry].entryPc
        lane.sp         = 0
        lane.done       = false
        lane.blocked    = false
        lane.helper     = false
        lane.discarded  = false
        lane.queryCount = 0
        if mod.checked
        {
            lane.unset.resize(mod.unset.count)
            Memory.copy(lane.unset.storage(), mod.unset.storage(), mod.unset.count * 4)
            lane.killed = false
        }
    }

    // Returns the slot of the buffer bound to an element of a descriptor array variable.
    mtd resolveBuffer(mod: *const Module, bindings: IBindings, variable, index: u32)->u32
        where ends .bufs
    {
        let key  = (cast(u64, variable) << 32) | index | (.cacheGen << 48)
        let hash = cast(u32, ((cast(u64, variable) * 0x9E3779B1) ^ (cast(u64, index) * 0x85EBCA77)) & 255)
        if .cacheKey[hash] == key + 1
        {
            return .cacheSlot[hash]
        }

        let res   = ref mod.resources[variable]
        let bytes = bindings.bufferBytes(res.set, res.binding, index)
        let slot  = cast(u32, .bufs.count)
        .bufs.add({cast #unconst(maybe [*] u8, bytes.buffer), bytes.count})
        .cacheKey[hash]  = key + 1
        .cacheSlot[hash] = slot
        return slot
    }

    // Returns the bytes that a pointer in buffer or push constant space designates.
    #[Swag.Inline]
    mtd bytesOf(w0: u32, size: *u64)->maybe [*] u8
    {
        if (w0 & 15) == SpacePush
        {
            deref size = .pushSize
            return .pushBase
        }

        let slot = ref .bufs[w0 >> 4]
        deref size = slot.size
        return slot.base
    }
}

impl Machine
{
    // Reads `words` words of a value from memory into `dst`, for any pointer.
    //
    // `explicit` selects the explicit layout of buffers, `type` and `context` describe the value
    // when its layout is not contiguous (`type` is `NoValue` otherwise).
    mtd loadValue(mod: *const Module, lane: *Lane, w0, w1: u32, words: u32, type, context: u32, dst: [*] u32)
    {
        switch w0 & 15
        {
        case SpaceLocal:
            if mod.holdsVariables(w1, words)
            {
                copyWords(dst, lane.mem.storage() + w1, words)
            }
            else
            {
                Memory.clear(dst, words * 4)
            }

        case SpaceShared:
            if cast(u64, w1) + words <= .shared.count
            {
                copyWords(dst, .shared.storage() + w1, words)
            }
            else
            {
                Memory.clear(dst, words * 4)
            }

        case SpaceBuffer, SpacePush:
            var size = 0_u64
            let base = .bytesOf(w0, ref size)
            if base == null
            {
                Memory.clear(dst, words * 4)
            }
            else if type == NoValue
            {
                if w1 + cast(u64, words) * 4 <= size
                {
                    copyWords(dst, asWords(base + w1), words)
                }
                else
                {
                    Memory.clear(dst, words * 4)
                }
            }
            else
            {
                Memory.clear(dst, words * 4)
                loadExplicit(mod, type, context, base, size, w1, dst)
            }

        default:

            // A descriptor: the value is the pair that names it, repeated for a combined image sampler.
            dst[0] = w0
            dst[1] = w1
            if words == 4
            {
                dst[2] = w0
                dst[3] = w1
            }
        }
    }

    // Writes `words` words of a value to memory, for any pointer.
    mtd storeValue(mod: *const Module, lane: *Lane, w0, w1: u32, words: u32, type, context: u32, src: [*] u32)
    {
        switch w0 & 15
        {
        case SpaceLocal:
            if mod.holdsVariables(w1, words)
            {
                copyWords(lane.mem.storage() + w1, src, words)
            }

        case SpaceShared:
            if cast(u64, w1) + words <= .shared.count
            {
                copyWords(.shared.storage() + w1, src, words)
            }

        case SpaceBuffer, SpacePush:
            if lane.helper
            {
                return
            }

            var size = 0_u64
            let base = .bytesOf(w0, ref size)
            if base == null
            {
                return
            }

            if type == NoValue
            {
                if w1 + cast(u64, words) * 4 <= size
                {
                    copyWords(asWords(base + w1), src, words)
                }
            }
            else
            {
                storeExplicit(mod, type, context, base, size, w1, src)
            }

        default:
            break
        }
    }

    // Returns the word that an atomic operation reads and writes, or a sink for an access outside the memory.
    mtd atomicWord(mod: *const Module, lane: *Lane, w0, w1: u32)->*u32
        where result from me or lane
    {
        switch w0 & 15
        {
        case SpaceLocal:
            if mod.holdsVariables(w1, 1)
            {
                return ref lane.mem[w1]
            }

        case SpaceShared:
            if w1 < .shared.count
            {
                return ref .shared[w1]
            }

        case SpaceBuffer:
            var size = 0_u64
            let base = .bytesOf(w0, ref size)
            if base != null and (w1 & 3) == 0 and cast(u64, w1) + 4 <= size
            {
                return cast(*u32, cast(*void, base + w1))
            }

        case SpaceImage:
            if w1 < TexelUnbound
            {
                var size = 0_u64
                return cast(*u32, cast(*void, unwrap .bytesOf(w0, ref size) + w1))
            }

        default:
            break
        }

        .sink = 0
        return ref .sink
    }

    // Applies the moves of a branch edge, the copies that feed the phis of its target, in each of the
    // memories `mems`.
    #[Swag.NoInline, Swag.Safety(.All, false)]
    mtd applyMoves(mod: *const Module, mems: [*] const u64, count, index: u32)
    {
        let first    = mod.moves.storage() + index
        let moves    = first[0]
        let overlaps = first[1] != 0
        if not overlaps
        {
            for i in moves
            {
                let move = first + 2 + i * 3
                for lane in count
                {
                    let mem = groupPtr(mems[lane])
                    copyWords(mem + move[0], mem + move[1], move[2])
                }
            }

            return
        }

        // The destinations overlap the sources: read everything before writing.
        let tmp = .tmp.storage()
        for lane in count
        {
            let mem  = groupPtr(mems[lane])
            var used = 0_u32
            for i in moves
            {
                let move = first + 2 + i * 3
                copyWords(tmp + used, mem + move[1], move[2])
                used += move[2]
            }

            used = 0
            for i in moves
            {
                let move = first + 2 + i * 3
                copyWords(mem + move[0], tmp + used, move[2])
                used += move[2]
            }
        }
    }
}

// Copies `count` components of 8 or 16 bits from a buffer to the register layout.
func loadComponents(dst: [*] u32, src: [*] const u8, count, bytes: u32)
{
    for i in count
    {
        dst[i] = bytes == 1 ? cast(u32, src[i]) : Math.make16(src[i * 2 + 1], src[i * 2])
    }
}

// Copies `count` components of 8 or 16 bits from the register layout to a buffer.
func storeComponents(dst: [*] u8, src: [*] const u32, count, bytes: u32)
{
    for i in count
    {
        dst[i * bytes] = cast(u8, src[i] & 0xFF)
        if bytes == 2
        {
            dst[i * 2 + 1] = cast(u8, (src[i] >> 8) & 0xFF)
        }
    }
}

// Reads a column of a row-major matrix, whose components are `stride` bytes apart.
func loadRowMajorColumn(mod: *const Module, type, stride: u32, base: [*] u8, size: u64, offset: u32, dst: [*] u32, count: u32)
{
    for r in count
    {
        loadExplicit(mod, type, 0, base, size, offset + r * stride, dst + r * mod.types[type].words)
    }
}

// Writes a column of a row-major matrix, whose components are `stride` bytes apart.
func storeRowMajorColumn(mod: *const Module, type, stride: u32, base: [*] u8, size: u64, offset: u32, src: [*] u32, count: u32)
{
    for r in count
    {
        storeExplicit(mod, type, 0, base, size, offset + r * stride, src + r * mod.types[type].words)
    }
}

// Reads a value with the explicit layout of a buffer into register words, zero outside the buffer.
func loadExplicit(mod: *const Module, type, context: u32, base: [*] u8, size: u64, offset: u32, dst: [*] u32)
{
    let info = ref mod.types[type]
    switch info.kind
    {
    case .Bool, .Int, .Float, .Vector, .Pointer:
        let bytes = cast(u64, info.words) * Math.min(info.elemBytes, 4)
        if offset + bytes <= size
        {
            if (context & 0x8000_0000) != 0 and info.kind == .Vector
            {
                loadRowMajorColumn(mod, info.elem, context & 0x7FFF_FFFF, base, size, offset, dst, info.count)
            }
            else if info.elemBytes < 4
            {
                loadComponents(dst, base + offset, info.words, info.elemBytes)
            }
            else
            {
                Memory.copy(dst, base + offset, bytes)
            }
        }

    case .Matrix:
        let column = ref mod.types[info.elem]
        let stride = context & 0x7FFF_FFFF
        if (context & 0x8000_0000) != 0
        {
            // Row-major: the elements of a column are one stride apart.
            for c in info.count
            {
                if info.elemBytes != 4
                {
                    loadRowMajorColumn(mod, column.elem, stride, base, size, offset + c * info.elemBytes, dst + c * column.words, column.count)
                    continue
                }

                for r in column.words
                {
                    let at = cast(u64, offset) + cast(u64, r) * stride + cast(u64, c) * 4
                    if at + 4 <= size
                    {
                        Memory.copy(dst + c * column.words + r, base + at, 4)
                    }
                }
            }
        }
        else
        {
            for c in info.count
            {
                loadExplicit(mod, info.elem, context, base, size, offset + c * stride, dst + c * column.words)
            }
        }

    case .Array:
        let elem = ref mod.types[info.elem]
        for i in info.count
        {
            loadExplicit(mod, info.elem, context, base, size, offset + i * info.arrayStride, dst + i * elem.words)
        }

    case .Struct:
        for i in info.count
        {
            let member = ref mod.members[info.first + i]
            let ctx    = layoutContext(member)
            loadExplicit(mod, member.type, ctx, base, size, offset + member.offset, dst + member.wordOffset)
        }

    default:
        break
    }
}

// Writes register words with the explicit layout of a buffer, ignoring what falls outside it.
func storeExplicit(mod: *const Module, type, context: u32, base: [*] u8, size: u64, offset: u32, src: [*] u32)
{
    let info = ref mod.types[type]
    switch info.kind
    {
    case .Bool, .Int, .Float, .Vector, .Pointer:
        let bytes = cast(u64, info.words) * Math.min(info.elemBytes, 4)
        if offset + bytes <= size
        {
            if (context & 0x8000_0000) != 0 and info.kind == .Vector
            {
                storeRowMajorColumn(mod, info.elem, context & 0x7FFF_FFFF, base, size, offset, src, info.count)
            }
            else if info.elemBytes < 4
            {
                storeComponents(base + offset, src, info.words, info.elemBytes)
            }
            else
            {
                Memory.copy(base + offset, src, bytes)
            }
        }

    case .Matrix:
        let column = ref mod.types[info.elem]
        let stride = context & 0x7FFF_FFFF
        if (context & 0x8000_0000) != 0
        {
            for c in info.count
            {
                if info.elemBytes != 4
                {
                    storeRowMajorColumn(mod, column.elem, stride, base, size, offset + c * info.elemBytes, src + c * column.words, column.count)
                    continue
                }

                for r in column.words
                {
                    let at = cast(u64, offset) + cast(u64, r) * stride + cast(u64, c) * 4
                    if at + 4 <= size
                    {
                        Memory.copy(base + at, src + c * column.words + r, 4)
                    }
                }
            }
        }
        else
        {
            for c in info.count
            {
                storeExplicit(mod, info.elem, context, base, size, offset + c * stride, src + c * column.words)
            }
        }

    case .Array:
        let elem = ref mod.types[info.elem]
        for i in info.count
        {
            storeExplicit(mod, info.elem, context, base, size, offset + i * info.arrayStride, src + i * elem.words)
        }

    case .Struct:
        for i in info.count
        {
            let member = ref mod.members[info.first + i]
            let ctx    = layoutContext(member)
            storeExplicit(mod, member.type, ctx, base, size, offset + member.offset, src + member.wordOffset)
        }

    default:
        break
    }
}

impl Machine
{
    // Runs lanes that stand at the same place until their entry function returns, they reach an
    // instruction that needs other lanes, or an `Ins.Meet`.
    //
    // The lanes advance together: every instruction runs for each of them before the next one is
    // fetched. When a branch sends them to different places, each is left at its own target, and the
    // result is true: the paths meet again at `Machine.meeting`.
    #[Swag.Safety(.All, false)]
    mtd exec(mod: *const Module, bindings: IBindings, group: *const LaneGroup)->bool
    {
        let code  = mod.code.storage()
        let lanes = .lanes.storage()
        let index = group.index.buffer
        let cnt   = group.count
        let lead  = lanes + index[0]
        var k     = 0_u32
        while k < cnt
        {
            .groupMem[k]   = cast(u64, cast(*void, lanes[index[k]].mem.storage()))
            .groupUnset[k] = cast(u64, cast(*void, lanes[index[k]].unset.storage()))
            k += 1
        }

        var pc    = lead.pc
        var steps = 0_u64
        defer .retired += steps * cnt

        for
        {
            steps += 1
            switch cast(Ins, code[pc])
            {
            case Ins.Nop:
                pc += 1

            case Ins.Copy1:
                var ln = 0_u32
                while ln < cnt
                {
                    let mem = groupPtr(me.groupMem[ln])

                    mem[code[pc + 1]] = mem[code[pc + 2]]
                    ln += 1
                }

                pc += 3

            case Ins.Copy:
                let d  = code[pc + 1]
                let a  = code[pc + 2]
                let n  = code[pc + 3]
                var ln = 0_u32
                while ln < cnt
                {
                    let mem = groupPtr(me.groupMem[ln])

                    if n == 3
                    {
                        let x = mem[a]
                        let y = mem[a + 1]
                        let z = mem[a + 2]
                        mem[d]     = x
                        mem[d + 1] = y
                        mem[d + 2] = z
                    }
                    else
                    {
                        copyWords(mem + d, mem + a, n)
                    }

                    ln += 1
                }

                pc += 4

            case Ins.IAdd:
                let d  = code[pc + 1]
                let a  = code[pc + 2]
                let b  = code[pc + 3]
                var ln = 0_u32
                while ln < cnt
                {
                    let mem = groupPtr(me.groupMem[ln])

                    for i in code[pc + 4]
                    {
                        mem[d + i] = mem[a + i] + mem[b + i]
                    }

                    ln += 1
                }

                pc += 5

            case Ins.ISub:
                let d  = code[pc + 1]
                let a  = code[pc + 2]
                let b  = code[pc + 3]
                var ln = 0_u32
                while ln < cnt
                {
                    let mem = groupPtr(me.groupMem[ln])

                    for i in code[pc + 4]
                    {
                        mem[d + i] = mem[a + i] - mem[b + i]
                    }

                    ln += 1
                }

                pc += 5

            case Ins.IMul:
                let d  = code[pc + 1]
                let a  = code[pc + 2]
                let b  = code[pc + 3]
                var ln = 0_u32
                while ln < cnt
                {
                    let mem = groupPtr(me.groupMem[ln])

                    for i in code[pc + 4]
                    {
                        mem[d + i] = mem[a + i] * mem[b + i]
                    }

                    ln += 1
                }

                pc += 5

            case Ins.UDiv:
                let d  = code[pc + 1]
                let a  = code[pc + 2]
                let b  = code[pc + 3]
                var ln = 0_u32
                while ln < cnt
                {
                    let mem = groupPtr(me.groupMem[ln])

                    for i in code[pc + 4]
                    {
                        mem[d + i] = mem[b + i] == 0 ? 0 : mem[a + i] / mem[b + i]
                    }

                    ln += 1
                }

                pc += 5

            case Ins.UMod:
                let d  = code[pc + 1]
                let a  = code[pc + 2]
                let b  = code[pc + 3]
                var ln = 0_u32
                while ln < cnt
                {
                    let mem = groupPtr(me.groupMem[ln])

                    for i in code[pc + 4]
                    {
                        mem[d + i] = mem[b + i] == 0 ? 0 : mem[a + i] % mem[b + i]
                    }

                    ln += 1
                }

                pc += 5

            case Ins.SDiv:
                let d  = code[pc + 1]
                let a  = code[pc + 2]
                let b  = code[pc + 3]
                var ln = 0_u32
                while ln < cnt
                {
                    let mem  = groupPtr(me.groupMem[ln])
                    let mems = asS32(mem)

                    for i in code[pc + 4]
                    {
                        let x = mems[a + i]
                        let y = mems[b + i]
                        mems[d + i] = y == 0 ? 0 : (y == -1 ? 0 - x : x / y)
                    }

                    ln += 1
                }

                pc += 5

            case Ins.SRem:
                let d  = code[pc + 1]
                let a  = code[pc + 2]
                let b  = code[pc + 3]
                var ln = 0_u32
                while ln < cnt
                {
                    let mem  = groupPtr(me.groupMem[ln])
                    let mems = asS32(mem)

                    for i in code[pc + 4]
                    {
                        let x = mems[a + i]
                        let y = mems[b + i]
                        mems[d + i] = (y == 0 or y == -1) ? 0 : x % y
                    }

                    ln += 1
                }

                pc += 5

            case Ins.SMod:
                let d  = code[pc + 1]
                let a  = code[pc + 2]
                let b  = code[pc + 3]
                var ln = 0_u32
                while ln < cnt
                {
                    let mem  = groupPtr(me.groupMem[ln])
                    let mems = asS32(mem)

                    for i in code[pc + 4]
                    {
                        let x = mems[a + i]
                        let y = mems[b + i]
                        var r = 0_s32
                        if y != 0 and y != -1
                        {
                            r = x % y
                            if r != 0 and ((r ^ y) < 0)
                            {
                                r += y
                            }
                        }

                        mems[d + i] = r
                    }

                    ln += 1
                }

                pc += 5

            case Ins.Shl:
                let d  = code[pc + 1]
                let a  = code[pc + 2]
                let b  = code[pc + 3]
                var ln = 0_u32
                while ln < cnt
                {
                    let mem = groupPtr(me.groupMem[ln])

                    for i in code[pc + 4]
                    {
                        mem[d + i] = mem[a + i] << (mem[b + i] & 31)
                    }

                    ln += 1
                }

                pc += 5

            case Ins.ShrL:
                let d  = code[pc + 1]
                let a  = code[pc + 2]
                let b  = code[pc + 3]
                var ln = 0_u32
                while ln < cnt
                {
                    let mem = groupPtr(me.groupMem[ln])

                    for i in code[pc + 4]
                    {
                        mem[d + i] = mem[a + i] >> (mem[b + i] & 31)
                    }

                    ln += 1
                }

                pc += 5

            case Ins.ShrA:
                let d  = code[pc + 1]
                let a  = code[pc + 2]
                let b  = code[pc + 3]
                var ln = 0_u32
                while ln < cnt
                {
                    let mem  = groupPtr(me.groupMem[ln])
                    let mems = asS32(mem)

                    for i in code[pc + 4]
                    {
                        mems[d + i] = mems[a + i] >> (mem[b + i] & 31)
                    }

                    ln += 1
                }

                pc += 5

            case Ins.Or:
                let d  = code[pc + 1]
                let a  = code[pc + 2]
                let b  = code[pc + 3]
                var ln = 0_u32
                while ln < cnt
                {
                    let mem = groupPtr(me.groupMem[ln])

                    for i in code[pc + 4]
                    {
                        mem[d + i] = mem[a + i] | mem[b + i]
                    }

                    ln += 1
                }

                pc += 5

            case Ins.Xor:
                let d  = code[pc + 1]
                let a  = code[pc + 2]
                let b  = code[pc + 3]
                var ln = 0_u32
                while ln < cnt
                {
                    let mem = groupPtr(me.groupMem[ln])

                    for i in code[pc + 4]
                    {
                        mem[d + i] = mem[a + i] ^ mem[b + i]
                    }

                    ln += 1
                }

                pc += 5

            case Ins.And:
                let d  = code[pc + 1]
                let a  = code[pc + 2]
                let b  = code[pc + 3]
                var ln = 0_u32
                while ln < cnt
                {
                    let mem = groupPtr(me.groupMem[ln])

                    for i in code[pc + 4]
                    {
                        mem[d + i] = mem[a + i] & mem[b + i]
                    }

                    ln += 1
                }

                pc += 5

            case Ins.FAdd:
                let d  = code[pc + 1]
                let a  = code[pc + 2]
                let b  = code[pc + 3]
                var ln = 0_u32
                while ln < cnt
                {
                    let mem  = groupPtr(me.groupMem[ln])
                    let memf = asF32(mem)

                    for i in code[pc + 4]
                    {
                        memf[d + i] = memf[a + i] + memf[b + i]
                    }

                    ln += 1
                }

                pc += 5

            case Ins.FSub:
                let d  = code[pc + 1]
                let a  = code[pc + 2]
                let b  = code[pc + 3]
                var ln = 0_u32
                while ln < cnt
                {
                    let mem  = groupPtr(me.groupMem[ln])
                    let memf = asF32(mem)

                    for i in code[pc + 4]
                    {
                        memf[d + i] = memf[a + i] - memf[b + i]
                    }

                    ln += 1
                }

                pc += 5

            case Ins.FMul:
                let d  = code[pc + 1]
                let a  = code[pc + 2]
                let b  = code[pc + 3]
                let n  = code[pc + 4]
                var ln = 0_u32
                while ln < cnt
                {
                    let mem  = groupPtr(me.groupMem[ln])
                    let memf = asF32(mem)

                    if n == 1
                    {
                        memf[d] = memf[a] * memf[b]
                    }
                    else
                    {
                        for i in n
                        {
                            memf[d + i] = memf[a + i] * memf[b + i]
                        }
                    }

                    ln += 1
                }

                pc += 5

            case Ins.FDiv:
                let d  = code[pc + 1]
                let a  = code[pc + 2]
                let b  = code[pc + 3]
                var ln = 0_u32
                while ln < cnt
                {
                    let mem  = groupPtr(me.groupMem[ln])
                    let memf = asF32(mem)

                    for i in code[pc + 4]
                    {
                        memf[d + i] = memf[a + i] / memf[b + i]
                    }

                    ln += 1
                }

                pc += 5

            case Ins.FRem:
                let d  = code[pc + 1]
                let a  = code[pc + 2]
                let b  = code[pc + 3]
                var ln = 0_u32
                while ln < cnt
                {
                    let mem  = groupPtr(me.groupMem[ln])
                    let memf = asF32(mem)

                    for i in code[pc + 4]
                    {
                        let x = memf[a + i]
                        let y = memf[b + i]
                        let q = Math.trunc(x / y)
                        memf[d + i] = Math.mulAdd(-y, q, x)
                    }

                    ln += 1
                }

                pc += 5

            case Ins.FMod:
                let d  = code[pc + 1]
                let a  = code[pc + 2]
                let b  = code[pc + 3]
                var ln = 0_u32
                while ln < cnt
                {
                    let mem  = groupPtr(me.groupMem[ln])
                    let memf = asF32(mem)

                    for i in code[pc + 4]
                    {
                        let x = memf[a + i]
                        let y = memf[b + i]
                        let q = Math.floor(x / y)
                        memf[d + i] = Math.mulAdd(-y, q, x)
                    }

                    ln += 1
                }

                pc += 5

            case Ins.IEq:
                let d  = code[pc + 1]
                let a  = code[pc + 2]
                let b  = code[pc + 3]
                var ln = 0_u32
                while ln < cnt
                {
                    let mem = groupPtr(me.groupMem[ln])

                    for i in code[pc + 4]
                    {
                        mem[d + i] = mem[a + i] == mem[b + i] ? 1 : 0
                    }

                    ln += 1
                }

                pc += 5

            case Ins.INe:
                let d  = code[pc + 1]
                let a  = code[pc + 2]
                let b  = code[pc + 3]
                var ln = 0_u32
                while ln < cnt
                {
                    let mem = groupPtr(me.groupMem[ln])

                    for i in code[pc + 4]
                    {
                        mem[d + i] = mem[a + i] != mem[b + i] ? 1 : 0
                    }

                    ln += 1
                }

                pc += 5

            case Ins.UGt:
                let d  = code[pc + 1]
                let a  = code[pc + 2]
                let b  = code[pc + 3]
                var ln = 0_u32
                while ln < cnt
                {
                    let mem = groupPtr(me.groupMem[ln])

                    for i in code[pc + 4]
                    {
                        mem[d + i] = mem[a + i] > mem[b + i] ? 1 : 0
                    }

                    ln += 1
                }

                pc += 5

            case Ins.UGe:
                let d  = code[pc + 1]
                let a  = code[pc + 2]
                let b  = code[pc + 3]
                var ln = 0_u32
                while ln < cnt
                {
                    let mem = groupPtr(me.groupMem[ln])

                    for i in code[pc + 4]
                    {
                        mem[d + i] = mem[a + i] >= mem[b + i] ? 1 : 0
                    }

                    ln += 1
                }

                pc += 5

            case Ins.ULt:
                let d  = code[pc + 1]
                let a  = code[pc + 2]
                let b  = code[pc + 3]
                var ln = 0_u32
                while ln < cnt
                {
                    let mem = groupPtr(me.groupMem[ln])

                    for i in code[pc + 4]
                    {
                        mem[d + i] = mem[a + i] < mem[b + i] ? 1 : 0
                    }

                    ln += 1
                }

                pc += 5

            case Ins.ULe:
                let d  = code[pc + 1]
                let a  = code[pc + 2]
                let b  = code[pc + 3]
                var ln = 0_u32
                while ln < cnt
                {
                    let mem = groupPtr(me.groupMem[ln])

                    for i in code[pc + 4]
                    {
                        mem[d + i] = mem[a + i] <= mem[b + i] ? 1 : 0
                    }

                    ln += 1
                }

                pc += 5

            case Ins.SGt:
                let d  = code[pc + 1]
                let a  = code[pc + 2]
                let b  = code[pc + 3]
                var ln = 0_u32
                while ln < cnt
                {
                    let mem  = groupPtr(me.groupMem[ln])
                    let mems = asS32(mem)

                    for i in code[pc + 4]
                    {
                        mem[d + i] = mems[a + i] > mems[b + i] ? 1 : 0
                    }

                    ln += 1
                }

                pc += 5

            case Ins.SGe:
                let d  = code[pc + 1]
                let a  = code[pc + 2]
                let b  = code[pc + 3]
                var ln = 0_u32
                while ln < cnt
                {
                    let mem  = groupPtr(me.groupMem[ln])
                    let mems = asS32(mem)

                    for i in code[pc + 4]
                    {
                        mem[d + i] = mems[a + i] >= mems[b + i] ? 1 : 0
                    }

                    ln += 1
                }

                pc += 5

            case Ins.SLt:
                let d  = code[pc + 1]
                let a  = code[pc + 2]
                let b  = code[pc + 3]
                var ln = 0_u32
                while ln < cnt
                {
                    let mem  = groupPtr(me.groupMem[ln])
                    let mems = asS32(mem)

                    for i in code[pc + 4]
                    {
                        mem[d + i] = mems[a + i] < mems[b + i] ? 1 : 0
                    }

                    ln += 1
                }

                pc += 5

            case Ins.SLe:
                let d  = code[pc + 1]
                let a  = code[pc + 2]
                let b  = code[pc + 3]
                var ln = 0_u32
                while ln < cnt
                {
                    let mem  = groupPtr(me.groupMem[ln])
                    let mems = asS32(mem)

                    for i in code[pc + 4]
                    {
                        mem[d + i] = mems[a + i] <= mems[b + i] ? 1 : 0
                    }

                    ln += 1
                }

                pc += 5

            case Ins.FEq:
                let d  = code[pc + 1]
                let a  = code[pc + 2]
                let b  = code[pc + 3]
                var ln = 0_u32
                while ln < cnt
                {
                    let mem  = groupPtr(me.groupMem[ln])
                    let memf = asF32(mem)

                    for i in code[pc + 4]
                    {
                        mem[d + i] = memf[a + i] == memf[b + i] ? 1 : 0
                    }

                    ln += 1
                }

                pc += 5

            case Ins.FNe:
                let d  = code[pc + 1]
                let a  = code[pc + 2]
                let b  = code[pc + 3]
                var ln = 0_u32
                while ln < cnt
                {
                    let mem  = groupPtr(me.groupMem[ln])
                    let memf = asF32(mem)

                    for i in code[pc + 4]
                    {
                        let x = memf[a + i]
                        let y = memf[b + i]
                        mem[d + i] = (not (Math.isNaN(x) or Math.isNaN(y)) and x != y) ? 1 : 0
                    }

                    ln += 1
                }

                pc += 5

            case Ins.FLt:
                let d  = code[pc + 1]
                let a  = code[pc + 2]
                let b  = code[pc + 3]
                var ln = 0_u32
                while ln < cnt
                {
                    let mem  = groupPtr(me.groupMem[ln])
                    let memf = asF32(mem)

                    for i in code[pc + 4]
                    {
                        mem[d + i] = memf[a + i] < memf[b + i] ? 1 : 0
                    }

                    ln += 1
                }

                pc += 5

            case Ins.FGt:
                let d  = code[pc + 1]
                let a  = code[pc + 2]
                let b  = code[pc + 3]
                var ln = 0_u32
                while ln < cnt
                {
                    let mem  = groupPtr(me.groupMem[ln])
                    let memf = asF32(mem)

                    for i in code[pc + 4]
                    {
                        mem[d + i] = memf[a + i] > memf[b + i] ? 1 : 0
                    }

                    ln += 1
                }

                pc += 5

            case Ins.FLe:
                let d  = code[pc + 1]
                let a  = code[pc + 2]
                let b  = code[pc + 3]
                var ln = 0_u32
                while ln < cnt
                {
                    let mem  = groupPtr(me.groupMem[ln])
                    let memf = asF32(mem)

                    for i in code[pc + 4]
                    {
                        mem[d + i] = memf[a + i] <= memf[b + i] ? 1 : 0
                    }

                    ln += 1
                }

                pc += 5

            case Ins.FGe:
                let d  = code[pc + 1]
                let a  = code[pc + 2]
                let b  = code[pc + 3]
                var ln = 0_u32
                while ln < cnt
                {
                    let mem  = groupPtr(me.groupMem[ln])
                    let memf = asF32(mem)

                    for i in code[pc + 4]
                    {
                        mem[d + i] = memf[a + i] >= memf[b + i] ? 1 : 0
                    }

                    ln += 1
                }

                pc += 5

            case Ins.FUEq:
                let d  = code[pc + 1]
                let a  = code[pc + 2]
                let b  = code[pc + 3]
                var ln = 0_u32
                while ln < cnt
                {
                    let mem  = groupPtr(me.groupMem[ln])
                    let memf = asF32(mem)

                    for i in code[pc + 4]
                    {
                        let x = memf[a + i]
                        let y = memf[b + i]
                        mem[d + i] = (x == y or Math.isNaN(x) or Math.isNaN(y)) ? 1 : 0
                    }

                    ln += 1
                }

                pc += 5

            case Ins.FUNe:
                let d  = code[pc + 1]
                let a  = code[pc + 2]
                let b  = code[pc + 3]
                var ln = 0_u32
                while ln < cnt
                {
                    let mem  = groupPtr(me.groupMem[ln])
                    let memf = asF32(mem)

                    for i in code[pc + 4]
                    {
                        mem[d + i] = (memf[a + i] != memf[b + i] or
                                      Math.isNaN(memf[a + i]) or
                                      Math.isNaN(memf[b + i])) ? 1 : 0
                    }

                    ln += 1
                }

                pc += 5

            case Ins.FULt:
                let d  = code[pc + 1]
                let a  = code[pc + 2]
                let b  = code[pc + 3]
                var ln = 0_u32
                while ln < cnt
                {
                    let mem  = groupPtr(me.groupMem[ln])
                    let memf = asF32(mem)

                    for i in code[pc + 4]
                    {
                        mem[d + i] = (memf[a + i] < memf[b + i] or
                                      Math.isNaN(memf[a + i]) or
                                      Math.isNaN(memf[b + i])) ? 1 : 0
                    }

                    ln += 1
                }

                pc += 5

            case Ins.FUGt:
                let d  = code[pc + 1]
                let a  = code[pc + 2]
                let b  = code[pc + 3]
                var ln = 0_u32
                while ln < cnt
                {
                    let mem  = groupPtr(me.groupMem[ln])
                    let memf = asF32(mem)

                    for i in code[pc + 4]
                    {
                        mem[d + i] = (memf[a + i] > memf[b + i] or
                                      Math.isNaN(memf[a + i]) or
                                      Math.isNaN(memf[b + i])) ? 1 : 0
                    }

                    ln += 1
                }

                pc += 5

            case Ins.FULe:
                let d  = code[pc + 1]
                let a  = code[pc + 2]
                let b  = code[pc + 3]
                var ln = 0_u32
                while ln < cnt
                {
                    let mem  = groupPtr(me.groupMem[ln])
                    let memf = asF32(mem)

                    for i in code[pc + 4]
                    {
                        mem[d + i] = (memf[a + i] <= memf[b + i] or
                                      Math.isNaN(memf[a + i]) or
                                      Math.isNaN(memf[b + i])) ? 1 : 0
                    }

                    ln += 1
                }

                pc += 5

            case Ins.FUGe:
                let d  = code[pc + 1]
                let a  = code[pc + 2]
                let b  = code[pc + 3]
                var ln = 0_u32
                while ln < cnt
                {
                    let mem  = groupPtr(me.groupMem[ln])
                    let memf = asF32(mem)

                    for i in code[pc + 4]
                    {
                        mem[d + i] = (memf[a + i] >= memf[b + i] or
                                      Math.isNaN(memf[a + i]) or
                                      Math.isNaN(memf[b + i])) ? 1 : 0
                    }

                    ln += 1
                }

                pc += 5

            case Ins.FOrdered:
                let d  = code[pc + 1]
                let a  = code[pc + 2]
                let b  = code[pc + 3]
                var ln = 0_u32
                while ln < cnt
                {
                    let mem  = groupPtr(me.groupMem[ln])
                    let memf = asF32(mem)

                    for i in code[pc + 4]
                    {
                        mem[d + i] = not (Math.isNaN(memf[a + i]) or Math.isNaN(memf[b + i])) ? 1 : 0
                    }

                    ln += 1
                }

                pc += 5

            case Ins.FUnordered:
                let d  = code[pc + 1]
                let a  = code[pc + 2]
                let b  = code[pc + 3]
                var ln = 0_u32
                while ln < cnt
                {
                    let mem  = groupPtr(me.groupMem[ln])
                    let memf = asF32(mem)

                    for i in code[pc + 4]
                    {
                        mem[d + i] = (Math.isNaN(memf[a + i]) or Math.isNaN(memf[b + i])) ? 1 : 0
                    }

                    ln += 1
                }

                pc += 5

            case Ins.IAddCarry:
                let d  = code[pc + 1]
                let a  = code[pc + 2]
                let b  = code[pc + 3]
                let n  = code[pc + 4]
                var ln = 0_u32
                while ln < cnt
                {
                    let mem = groupPtr(me.groupMem[ln])

                    for i in n
                    {
                        let sum = mem[a + i] + mem[b + i]
                        mem[d + i]     = sum
                        mem[d + n + i] = sum < mem[a + i] ? 1 : 0
                    }

                    ln += 1
                }

                pc += 5

            case Ins.ISubBorrow:
                let d  = code[pc + 1]
                let a  = code[pc + 2]
                let b  = code[pc + 3]
                let n  = code[pc + 4]
                var ln = 0_u32
                while ln < cnt
                {
                    let mem = groupPtr(me.groupMem[ln])

                    for i in n
                    {
                        mem[d + i]     = mem[a + i] - mem[b + i]
                        mem[d + n + i] = mem[a + i] < mem[b + i] ? 1 : 0
                    }

                    ln += 1
                }

                pc += 5

            case Ins.UMulExt:
                let d  = code[pc + 1]
                let a  = code[pc + 2]
                let b  = code[pc + 3]
                let n  = code[pc + 4]
                var ln = 0_u32
                while ln < cnt
                {
                    let mem = groupPtr(me.groupMem[ln])

                    for i in n
                    {
                        let product = cast(u64, mem[a + i]) * cast(u64, mem[b + i])
                        mem[d + i]     = cast(u32, product & 0xFFFF_FFFF)
                        mem[d + n + i] = cast(u32, product >> 32)
                    }

                    ln += 1
                }

                pc += 5

            case Ins.SMulExt:
                let d  = code[pc + 1]
                let a  = code[pc + 2]
                let b  = code[pc + 3]
                let n  = code[pc + 4]
                var ln = 0_u32
                while ln < cnt
                {
                    let mem  = groupPtr(me.groupMem[ln])
                    let mems = asS32(mem)

                    for i in n
                    {
                        let product = cast(s64, mems[a + i]) * cast(s64, mems[b + i])
                        let bits    = cast #bit (u64, product)
                        mem[d + i]     = cast(u32, bits & 0xFFFF_FFFF)
                        mem[d + n + i] = cast(u32, bits >> 32)
                    }

                    ln += 1
                }

                pc += 5

            case Ins.SNeg:
                let d  = code[pc + 1]
                let a  = code[pc + 2]
                var ln = 0_u32
                while ln < cnt
                {
                    let mem = groupPtr(me.groupMem[ln])

                    for i in code[pc + 3]
                    {
                        mem[d + i] = 0 - mem[a + i]
                    }

                    ln += 1
                }

                pc += 4

            case Ins.FNeg:
                let d  = code[pc + 1]
                let a  = code[pc + 2]
                var ln = 0_u32
                while ln < cnt
                {
                    let mem = groupPtr(me.groupMem[ln])

                    for i in code[pc + 3]
                    {
                        mem[d + i] = mem[a + i] ^ 0x8000_0000
                    }

                    ln += 1
                }

                pc += 4

            case Ins.Not:
                let d  = code[pc + 1]
                let a  = code[pc + 2]
                var ln = 0_u32
                while ln < cnt
                {
                    let mem = groupPtr(me.groupMem[ln])

                    for i in code[pc + 3]
                    {
                        mem[d + i] = ~mem[a + i]
                    }

                    ln += 1
                }

                pc += 4

            case Ins.LNot:
                let d  = code[pc + 1]
                let a  = code[pc + 2]
                var ln = 0_u32
                while ln < cnt
                {
                    let mem = groupPtr(me.groupMem[ln])

                    for i in code[pc + 3]
                    {
                        mem[d + i] = mem[a + i] == 0 ? 1 : 0
                    }

                    ln += 1
                }

                pc += 4

            case Ins.FToS:
                var ln = 0_u32
                while ln < cnt
                {
                    convertToSigned(groupPtr(me.groupMem[ln]), code + pc)
                    ln += 1
                }

                pc += 4

            case Ins.FToU:
                var ln = 0_u32
                while ln < cnt
                {
                    convertToUnsigned(groupPtr(me.groupMem[ln]), code + pc)
                    ln += 1
                }

                pc += 4

            case Ins.SToF:
                let d  = code[pc + 1]
                let a  = code[pc + 2]
                var ln = 0_u32
                while ln < cnt
                {
                    let mem  = groupPtr(me.groupMem[ln])
                    let memf = asF32(mem)
                    let mems = asS32(mem)

                    for i in code[pc + 3]
                    {
                        memf[d + i] = cast(f32, mems[a + i])
                    }

                    ln += 1
                }

                pc += 4

            case Ins.UToF:
                let d  = code[pc + 1]
                let a  = code[pc + 2]
                var ln = 0_u32
                while ln < cnt
                {
                    let mem  = groupPtr(me.groupMem[ln])
                    let memf = asF32(mem)

                    for i in code[pc + 3]
                    {
                        memf[d + i] = cast(f32, mem[a + i])
                    }

                    ln += 1
                }

                pc += 4

            case Ins.IsNan:
                let d  = code[pc + 1]
                let a  = code[pc + 2]
                var ln = 0_u32
                while ln < cnt
                {
                    let mem  = groupPtr(me.groupMem[ln])
                    let memf = asF32(mem)

                    for i in code[pc + 3]
                    {
                        mem[d + i] = Math.isNaN(memf[a + i]) ? 1 : 0
                    }

                    ln += 1
                }

                pc += 4

            case Ins.IsInf:
                let d  = code[pc + 1]
                let a  = code[pc + 2]
                var ln = 0_u32
                while ln < cnt
                {
                    let mem = groupPtr(me.groupMem[ln])

                    for i in code[pc + 3]
                    {
                        mem[d + i] = (mem[a + i] & 0x7FFF_FFFF) == 0x7F80_0000 ? 1 : 0
                    }

                    ln += 1
                }

                pc += 4

            case Ins.IsFinite:
                let d  = code[pc + 1]
                let a  = code[pc + 2]
                var ln = 0_u32
                while ln < cnt
                {
                    let mem = groupPtr(me.groupMem[ln])

                    for i in code[pc + 3]
                    {
                        mem[d + i] = (mem[a + i] & 0x7F80_0000) != 0x7F80_0000 ? 1 : 0
                    }

                    ln += 1
                }

                pc += 4

            case Ins.IsNormal:
                let d  = code[pc + 1]
                let a  = code[pc + 2]
                var ln = 0_u32
                while ln < cnt
                {
                    let mem = groupPtr(me.groupMem[ln])

                    for i in code[pc + 3]
                    {
                        let e = mem[a + i] & 0x7F80_0000
                        mem[d + i] = (e != 0 and e != 0x7F80_0000) ? 1 : 0
                    }

                    ln += 1
                }

                pc += 4

            case Ins.BitCount:
                let d  = code[pc + 1]
                let a  = code[pc + 2]
                var ln = 0_u32
                while ln < cnt
                {
                    let mem = groupPtr(me.groupMem[ln])

                    for i in code[pc + 3]
                    {
                        mem[d + i] = cast(u32, Swag.countOnes(mem[a + i]))
                    }

                    ln += 1
                }

                pc += 4

            case Ins.BitRev:
                let d  = code[pc + 1]
                let a  = code[pc + 2]
                var ln = 0_u32
                while ln < cnt
                {
                    let mem = groupPtr(me.groupMem[ln])

                    for i in code[pc + 3]
                    {
                        mem[d + i] = reverseBits(mem[a + i])
                    }

                    ln += 1
                }

                pc += 4

            case Ins.SignBit:
                let d  = code[pc + 1]
                let a  = code[pc + 2]
                var ln = 0_u32
                while ln < cnt
                {
                    let mem = groupPtr(me.groupMem[ln])

                    for i in code[pc + 3]
                    {
                        mem[d + i] = mem[a + i] >> 31
                    }

                    ln += 1
                }

                pc += 4

            case Ins.AnyOf:
                let d  = code[pc + 1]
                let a  = code[pc + 2]
                var ln = 0_u32
                while ln < cnt
                {
                    let mem = groupPtr(me.groupMem[ln])

                    var r = 0_u32
                    for i in code[pc + 3]
                    {
                        if mem[a + i] != 0
                        {
                            r = 1
                        }
                    }

                    mem[d] = r
                    ln     += 1
                }

                pc += 4

            case Ins.AllOf:
                let d  = code[pc + 1]
                let a  = code[pc + 2]
                var ln = 0_u32
                while ln < cnt
                {
                    let mem = groupPtr(me.groupMem[ln])

                    var r = 1_u32
                    for i in code[pc + 3]
                    {
                        if mem[a + i] == 0
                        {
                            r = 0
                        }
                    }

                    mem[d] = r
                    ln     += 1
                }

                pc += 4

            case Ins.Select:
                let d    = code[pc + 1]
                let c    = code[pc + 2]
                let a    = code[pc + 3]
                let b    = code[pc + 4]
                let step = code[pc + 6]
                var ln   = 0_u32
                while ln < cnt
                {
                    let mem = groupPtr(me.groupMem[ln])

                    for i in code[pc + 5]
                    {
                        mem[d + i] = mem[c + i * step] != 0 ? mem[a + i] : mem[b + i]
                    }

                    ln += 1
                }

                pc += 7

            case Ins.BitInsert:
                var ln = 0_u32
                while ln < cnt
                {
                    let mem = groupPtr(me.groupMem[ln])

                    let d      = code[pc + 1]
                    let base   = code[pc + 2]
                    let insert = code[pc + 3]
                    let offset = mem[code[pc + 4]]
                    let count  = mem[code[pc + 5]]
                    var mask   = 0_u32
                    if count != 0 and offset < 32 and count <= 32 - offset
                    {
                        mask = count == 32 ? 0xFFFF_FFFF : ((1_u32 << count) - 1) << offset
                    }

                    for i in code[pc + 6]
                    {
                        mem[d + i] = (mem[base + i] & ~mask) | ((mem[insert + i] << (offset & 31)) & mask)
                    }

                    ln += 1
                }

                pc += 7

            case Ins.BitExtractS:
                var ln = 0_u32
                while ln < cnt
                {
                    let mem  = groupPtr(me.groupMem[ln])
                    let mems = asS32(mem)

                    let d      = code[pc + 1]
                    let base   = code[pc + 2]
                    let offset = mem[code[pc + 3]]
                    let count  = mem[code[pc + 4]]
                    let inside = count != 0 and offset < 32 and count <= 32 - offset
                    for i in code[pc + 5]
                    {
                        mems[d + i] = inside ? (mems[base + i] << (32 - offset - count)) >> (32 - count) : 0
                    }

                    ln += 1
                }

                pc += 6

            case Ins.BitExtractU:
                var ln = 0_u32
                while ln < cnt
                {
                    let mem = groupPtr(me.groupMem[ln])

                    let d      = code[pc + 1]
                    let base   = code[pc + 2]
                    let offset = mem[code[pc + 3]]
                    let count  = mem[code[pc + 4]]
                    let inside = count != 0 and offset < 32 and count <= 32 - offset
                    for i in code[pc + 5]
                    {
                        mem[d + i] = inside ? (mem[base + i] << (32 - offset - count)) >> (32 - count) : 0
                    }

                    ln += 1
                }

                pc += 6

            case Ins.VecScalar:
                let d  = code[pc + 1]
                let v  = code[pc + 2]
                var ln = 0_u32
                while ln < cnt
                {
                    let mem  = groupPtr(me.groupMem[ln])
                    let memf = asF32(mem)

                    let s = memf[code[pc + 3]]
                    for i in code[pc + 4]
                    {
                        memf[d + i] = memf[v + i] * s
                    }

                    ln += 1
                }

                pc += 5

            case Ins.VecMat:
                var ln = 0_u32
                while ln < cnt
                {
                    let mem  = groupPtr(me.groupMem[ln])
                    let memf = asF32(mem)

                    let d    = code[pc + 1]
                    let v    = code[pc + 2]
                    let m    = code[pc + 3]
                    let cols = code[pc + 4]
                    let rows = code[pc + 5]
                    for c in cols
                    {
                        var sum = memf[v] * memf[m + c * rows]
                        for r in 1 until rows
                        {
                            sum = Math.mulAdd(memf[v + r], memf[m + c * rows + r], sum)
                        }

                        memf[d + c] = sum
                    }

                    ln += 1
                }

                pc += 6

            case Ins.MatVec:
                var ln = 0_u32
                while ln < cnt
                {
                    let mem  = groupPtr(me.groupMem[ln])
                    let memf = asF32(mem)

                    let d    = code[pc + 1]
                    let m    = code[pc + 2]
                    let v    = code[pc + 3]
                    let cols = code[pc + 4]
                    let rows = code[pc + 5]
                    for r in rows
                    {
                        var sum = memf[m + r] * memf[v]
                        for c in 1 until cols
                        {
                            sum = Math.mulAdd(memf[m + c * rows + r], memf[v + c], sum)
                        }

                        memf[d + r] = sum
                    }

                    ln += 1
                }

                pc += 6

            case Ins.MatMat:
                var ln = 0_u32
                while ln < cnt
                {
                    let mem  = groupPtr(me.groupMem[ln])
                    let memf = asF32(mem)

                    let d     = code[pc + 1]
                    let a     = code[pc + 2]
                    let b     = code[pc + 3]
                    let aCols = code[pc + 4]
                    let aRows = code[pc + 5]
                    let bCols = code[pc + 6]
                    for c in bCols
                    {
                        for r in aRows
                        {
                            var sum = memf[a + r] * memf[b + c * aCols]
                            for k in 1 until aCols
                            {
                                sum = Math.mulAdd(memf[a + k * aRows + r], memf[b + c * aCols + k], sum)
                            }

                            memf[d + c * aRows + r] = sum
                        }
                    }

                    ln += 1
                }

                pc += 7

            case Ins.Outer:
                var ln = 0_u32
                while ln < cnt
                {
                    let mem  = groupPtr(me.groupMem[ln])
                    let memf = asF32(mem)

                    let d     = code[pc + 1]
                    let a     = code[pc + 2]
                    let b     = code[pc + 3]
                    let rowsA = code[pc + 4]
                    let colsB = code[pc + 5]
                    for c in colsB
                    {
                        for r in rowsA
                        {
                            memf[d + c * rowsA + r] = memf[a + r] * memf[b + c]
                        }
                    }

                    ln += 1
                }

                pc += 6

            case Ins.Transpose:
                var ln = 0_u32
                while ln < cnt
                {
                    let mem = groupPtr(me.groupMem[ln])

                    let d    = code[pc + 1]
                    let m    = code[pc + 2]
                    let cols = code[pc + 3]
                    let rows = code[pc + 4]
                    for c in cols
                    {
                        for r in rows
                        {
                            mem[d + r * cols + c] = mem[m + c * rows + r]
                        }
                    }

                    ln += 1
                }

                pc += 5

            case Ins.Dot:
                let d  = code[pc + 1]
                let a  = code[pc + 2]
                let b  = code[pc + 3]
                let n  = code[pc + 4]
                var ln = 0_u32
                while ln < cnt
                {
                    let mem  = groupPtr(me.groupMem[ln])
                    let memf = asF32(mem)

                    var sum = memf[a] * memf[b]
                    for i in 1 until n
                    {
                        sum = Math.mulAdd(memf[a + i], memf[b + i], sum)
                    }

                    memf[d] = sum
                    ln      += 1
                }

                pc += 5

            case Ins.ExtractDyn:
                let d  = code[pc + 1]
                let v  = code[pc + 2]
                var ln = 0_u32
                while ln < cnt
                {
                    let mem = groupPtr(me.groupMem[ln])

                    let index = mem[code[pc + 3]]
                    let n     = code[pc + 4]
                    mem[d] = index < n ? mem[v + index] : 0
                    ln     += 1
                }

                pc += 5

            case Ins.InsertDyn:
                let d  = code[pc + 1]
                let v  = code[pc + 2]
                let c  = code[pc + 3]
                var ln = 0_u32
                while ln < cnt
                {
                    let mem = groupPtr(me.groupMem[ln])

                    let index = mem[code[pc + 4]]
                    let n     = code[pc + 5]
                    copyWords(mem + d, mem + v, n)
                    if index < n
                    {
                        mem[d + index] = mem[c]
                    }

                    ln += 1
                }

                pc += 6

            case Ins.LoadW:
                var ln = 0_u32
                while ln < cnt
                {
                    let lane = lanes + index[ln]
                    let mem  = groupPtr(me.groupMem[ln])

                    let p     = code[pc + 2]
                    let w0    = mem[p]
                    let w1    = mem[p + 1]
                    let words = code[pc + 3]
                    if w0 == SpaceLocal and mod.holdsVariables(w1, words)
                    {
                        // The common case: a value of the invocation memory.
                        let d = code[pc + 1]
                        if words == 1
                        {
                            mem[d] = mem[w1]
                        }
                        else
                        {
                            copyWords(mem + d, mem + w1, words)
                        }
                    }
                    else
                    {
                        me.loadValue(mod, lane, w0, w1, words, NoValue, 0, mem + code[pc + 1])
                    }

                    ln += 1
                }

                pc += 4

            case Ins.LoadB:
                let p  = code[pc + 2]
                var ln = 0_u32
                while ln < cnt
                {
                    let lane = lanes + index[ln]
                    let mem  = groupPtr(me.groupMem[ln])

                    me.loadValue(mod, lane, mem[p], mem[p + 1], code[pc + 3], NoValue, 0, mem + code[pc + 1])
                    ln += 1
                }

                pc += 4

            case Ins.LoadD:
                let p  = code[pc + 2]
                var ln = 0_u32
                while ln < cnt
                {
                    let lane = lanes + index[ln]
                    let mem  = groupPtr(me.groupMem[ln])

                    me.loadValue(mod, lane, mem[p], mem[p + 1], code[pc + 3], NoValue, 0, mem + code[pc + 1])
                    ln += 1
                }

                pc += 4

            case Ins.LoadX:
                let p    = code[pc + 2]
                let type = code[pc + 3]
                var ln   = 0_u32
                while ln < cnt
                {
                    let lane = lanes + index[ln]
                    let mem  = groupPtr(me.groupMem[ln])

                    me.loadValue(mod, lane, mem[p], mem[p + 1], mod.types[type].words, type, code[pc + 4], mem + code[pc + 1])
                    ln += 1
                }

                pc += 5

            case Ins.StoreW:
                let p  = code[pc + 1]
                var ln = 0_u32
                while ln < cnt
                {
                    let lane = lanes + index[ln]
                    let mem  = groupPtr(me.groupMem[ln])

                    me.storeValue(mod, lane, mem[p], mem[p + 1], code[pc + 3], NoValue, 0, mem + code[pc + 2])
                    ln += 1
                }

                pc += 4

            case Ins.StoreB:
                let p  = code[pc + 1]
                var ln = 0_u32
                while ln < cnt
                {
                    let lane = lanes + index[ln]
                    let mem  = groupPtr(me.groupMem[ln])

                    me.storeValue(mod, lane, mem[p], mem[p + 1], code[pc + 3], NoValue, 0, mem + code[pc + 2])
                    ln += 1
                }

                pc += 4

            case Ins.StoreX:
                let p    = code[pc + 1]
                let type = code[pc + 3]
                var ln   = 0_u32
                while ln < cnt
                {
                    let lane = lanes + index[ln]
                    let mem  = groupPtr(me.groupMem[ln])

                    me.storeValue(mod, lane, mem[p], mem[p + 1], mod.types[type].words, type, code[pc + 4], mem + code[pc + 2])
                    ln += 1
                }

                pc += 5

            case Ins.CopyMem:
                let dstP = code[pc + 1]
                let srcP = code[pc + 2]
                let type = code[pc + 3]
                var ln   = 0_u32
                while ln < cnt
                {
                    let lane = lanes + index[ln]
                    let mem  = groupPtr(me.groupMem[ln])

                    let words   = mod.types[type].words
                    let tmp     = me.tmp.storage()
                    let srcType = code[pc + 7] != 0 ? type : NoValue
                    let dstType = code[pc + 6] != 0 ? type : NoValue
                    me.loadValue(mod, lane, mem[srcP], mem[srcP + 1], words, srcType, code[pc + 5], tmp)
                    me.storeValue(mod, lane, mem[dstP], mem[dstP + 1], words, dstType, code[pc + 4], tmp)
                    ln += 1
                }

                pc += 8

            case Ins.PtrAdd:
                let d  = code[pc + 1]
                let p  = code[pc + 2]
                var ln = 0_u32
                while ln < cnt
                {
                    let mem = groupPtr(me.groupMem[ln])

                    let w0 = mem[p]
                    let w1 = mem[p + 1]
                    mem[d]     = w0
                    mem[d + 1] = w1 + code[pc + 3]
                    ln         += 1
                }

                pc += 4

            case Ins.PtrMad:
                let d  = code[pc + 1]
                let p  = code[pc + 2]
                var ln = 0_u32
                while ln < cnt
                {
                    let mem = groupPtr(me.groupMem[ln])

                    let w0 = mem[p]
                    let w1 = mem[p + 1]
                    mem[d]     = w0
                    mem[d + 1] = w1 + mem[code[pc + 3]] * code[pc + 4]
                    ln         += 1
                }

                pc += 5

            case Ins.DescBuf:
                let d  = code[pc + 1]
                var ln = 0_u32
                while ln < cnt
                {
                    let mem = groupPtr(me.groupMem[ln])

                    let slot = me.resolveBuffer(mod, bindings, code[pc + 2], mem[code[pc + 3]])
                    mem[d]     = SpaceBuffer | (slot << 4)
                    mem[d + 1] = 0
                    ln         += 1
                }

                pc += 4

            case Ins.DescIdx:
                let d  = code[pc + 1]
                var ln = 0_u32
                while ln < cnt
                {
                    let mem = groupPtr(me.groupMem[ln])

                    mem[d]     = SpaceDesc | (code[pc + 2] << 4)
                    mem[d + 1] = mem[code[pc + 3]]
                    ln         += 1
                }

                pc += 4

            case Ins.ArrayLen:
                let p  = code[pc + 2]
                var ln = 0_u32
                while ln < cnt
                {
                    let mem = groupPtr(me.groupMem[ln])

                    var size = 0_u64
                    discard me.bytesOf(mem[p], ref size)
                    let start  = cast(u64, mem[p + 1]) + code[pc + 3]
                    let stride = code[pc + 4]
                    mem[code[pc + 1]] = (stride == 0 or start > size) ? 0 : cast(u32, (size - start) / stride)
                    ln += 1
                }

                pc += 5

            case Ins.AtomicAdd:
                var ln = 0_u32
                while ln < cnt
                {
                    let lane = lanes + index[ln]
                    let mem  = groupPtr(me.groupMem[ln])

                    let target = me.atomicWord(mod, lane, mem[code[pc + 2]], mem[code[pc + 2] + 1])
                    let old    = deref target
                    if not lane.helper
                    {
                        deref target = old + mem[code[pc + 3]]
                    }

                    mem[code[pc + 1]] = old
                    ln += 1
                }

                pc += 4

            case Ins.AtomicSub:
                var ln = 0_u32
                while ln < cnt
                {
                    let lane = lanes + index[ln]
                    let mem  = groupPtr(me.groupMem[ln])

                    let target = me.atomicWord(mod, lane, mem[code[pc + 2]], mem[code[pc + 2] + 1])
                    let old    = deref target
                    if not lane.helper
                    {
                        deref target = old - mem[code[pc + 3]]
                    }

                    mem[code[pc + 1]] = old
                    ln += 1
                }

                pc += 4

            case Ins.AtomicSMin:
                var ln = 0_u32
                while ln < cnt
                {
                    let lane = lanes + index[ln]
                    let mem  = groupPtr(me.groupMem[ln])
                    let mems = asS32(mem)

                    let target = me.atomicWord(mod, lane, mem[code[pc + 2]], mem[code[pc + 2] + 1])
                    let old    = deref target
                    let v      = mems[code[pc + 3]]
                    if not lane.helper and cast(s32, old) > v
                    {
                        deref target = mem[code[pc + 3]]
                    }

                    mem[code[pc + 1]] = old
                    ln += 1
                }

                pc += 4

            case Ins.AtomicSMax:
                var ln = 0_u32
                while ln < cnt
                {
                    let lane = lanes + index[ln]
                    let mem  = groupPtr(me.groupMem[ln])
                    let mems = asS32(mem)

                    let target = me.atomicWord(mod, lane, mem[code[pc + 2]], mem[code[pc + 2] + 1])
                    let old    = deref target
                    let v      = mems[code[pc + 3]]
                    if not lane.helper and cast(s32, old) < v
                    {
                        deref target = mem[code[pc + 3]]
                    }

                    mem[code[pc + 1]] = old
                    ln += 1
                }

                pc += 4

            case Ins.AtomicUMin:
                var ln = 0_u32
                while ln < cnt
                {
                    let lane = lanes + index[ln]
                    let mem  = groupPtr(me.groupMem[ln])

                    let target = me.atomicWord(mod, lane, mem[code[pc + 2]], mem[code[pc + 2] + 1])
                    let old    = deref target
                    if not lane.helper and old > mem[code[pc + 3]]
                    {
                        deref target = mem[code[pc + 3]]
                    }

                    mem[code[pc + 1]] = old
                    ln += 1
                }

                pc += 4

            case Ins.AtomicUMax:
                var ln = 0_u32
                while ln < cnt
                {
                    let lane = lanes + index[ln]
                    let mem  = groupPtr(me.groupMem[ln])

                    let target = me.atomicWord(mod, lane, mem[code[pc + 2]], mem[code[pc + 2] + 1])
                    let old    = deref target
                    if not lane.helper and old < mem[code[pc + 3]]
                    {
                        deref target = mem[code[pc + 3]]
                    }

                    mem[code[pc + 1]] = old
                    ln += 1
                }

                pc += 4

            case Ins.AtomicAnd:
                var ln = 0_u32
                while ln < cnt
                {
                    let lane = lanes + index[ln]
                    let mem  = groupPtr(me.groupMem[ln])

                    let target = me.atomicWord(mod, lane, mem[code[pc + 2]], mem[code[pc + 2] + 1])
                    let old    = deref target
                    if not lane.helper
                    {
                        deref target = old & mem[code[pc + 3]]
                    }

                    mem[code[pc + 1]] = old
                    ln += 1
                }

                pc += 4

            case Ins.AtomicOr:
                var ln = 0_u32
                while ln < cnt
                {
                    let lane = lanes + index[ln]
                    let mem  = groupPtr(me.groupMem[ln])

                    let target = me.atomicWord(mod, lane, mem[code[pc + 2]], mem[code[pc + 2] + 1])
                    let old    = deref target
                    if not lane.helper
                    {
                        deref target = old | mem[code[pc + 3]]
                    }

                    mem[code[pc + 1]] = old
                    ln += 1
                }

                pc += 4

            case Ins.AtomicXor:
                var ln = 0_u32
                while ln < cnt
                {
                    let lane = lanes + index[ln]
                    let mem  = groupPtr(me.groupMem[ln])

                    let target = me.atomicWord(mod, lane, mem[code[pc + 2]], mem[code[pc + 2] + 1])
                    let old    = deref target
                    if not lane.helper
                    {
                        deref target = old ^ mem[code[pc + 3]]
                    }

                    mem[code[pc + 1]] = old
                    ln += 1
                }

                pc += 4

            case Ins.AtomicExch:
                var ln = 0_u32
                while ln < cnt
                {
                    let lane = lanes + index[ln]
                    let mem  = groupPtr(me.groupMem[ln])

                    let target = me.atomicWord(mod, lane, mem[code[pc + 2]], mem[code[pc + 2] + 1])
                    let old    = deref target
                    if not lane.helper
                    {
                        deref target = mem[code[pc + 3]]
                    }

                    mem[code[pc + 1]] = old
                    ln += 1
                }

                pc += 4

            case Ins.AtomicCas:
                var ln = 0_u32
                while ln < cnt
                {
                    let lane = lanes + index[ln]
                    let mem  = groupPtr(me.groupMem[ln])

                    let target = me.atomicWord(mod, lane, mem[code[pc + 2]], mem[code[pc + 2] + 1])
                    let old    = deref target
                    if not lane.helper and old == mem[code[pc + 3]]
                    {
                        deref target = mem[code[pc + 4]]
                    }

                    mem[code[pc + 1]] = old
                    ln += 1
                }

                pc += 5

            case Ins.AtomicLoad:
                var ln = 0_u32
                while ln < cnt
                {
                    let lane = lanes + index[ln]
                    let mem  = groupPtr(me.groupMem[ln])

                    let target = me.atomicWord(mod, lane, mem[code[pc + 2]], mem[code[pc + 2] + 1])
                    mem[code[pc + 1]] = deref target
                    ln += 1
                }

                pc += 3

            case Ins.AtomicStore:
                var ln = 0_u32
                while ln < cnt
                {
                    let lane = lanes + index[ln]
                    let mem  = groupPtr(me.groupMem[ln])

                    let target = me.atomicWord(mod, lane, mem[code[pc + 1]], mem[code[pc + 1] + 1])
                    if not lane.helper
                    {
                        deref target = mem[code[pc + 2]]
                    }

                    ln += 1
                }

                pc += 3

            case Ins.AtomicInc:
                var ln = 0_u32
                while ln < cnt
                {
                    let lane = lanes + index[ln]
                    let mem  = groupPtr(me.groupMem[ln])

                    let target = me.atomicWord(mod, lane, mem[code[pc + 2]], mem[code[pc + 2] + 1])
                    let old    = deref target
                    if not lane.helper
                    {
                        deref target = old + 1
                    }

                    mem[code[pc + 1]] = old
                    ln += 1
                }

                pc += 3

            case Ins.AtomicDec:
                var ln = 0_u32
                while ln < cnt
                {
                    let lane = lanes + index[ln]
                    let mem  = groupPtr(me.groupMem[ln])

                    let target = me.atomicWord(mod, lane, mem[code[pc + 2]], mem[code[pc + 2] + 1])
                    let old    = deref target
                    if not lane.helper
                    {
                        deref target = old - 1
                    }

                    mem[code[pc + 1]] = old
                    ln += 1
                }

                pc += 3

            case Ins.Int64:
                var ln = 0_u32
                while ln < cnt
                {
                    let mem = groupPtr(me.groupMem[ln])

                    execInt64(mem, code + pc)
                    ln += 1
                }

                pc += 7

            case Ins.Atomic64:
                var ln = 0_u32
                while ln < cnt
                {
                    let lane = lanes + index[ln]

                    me.execAtomic64(mod, lane, code + pc)
                    ln += 1
                }

                pc += 6

            case Ins.ExtInst:
                if not execCommonExt(ref me.groupMem[0], cnt, code + pc)
                {
                    var ln = 0_u32
                    while ln < cnt
                    {
                        execExtInst(mod, me, lanes + index[ln], code + pc)
                        ln += 1
                    }
                }

                pc += 5 + code[pc + 4] * 2

            case Ins.Br:
                let moves = code[pc + 2]
                if moves != 0
                {
                    me.applyMoves(mod, ref me.groupMem[0], cnt, moves)
                }

                pc = code[pc + 1]

            case Ins.BrCond:
                let cond  = code[pc + 1]
                var taken = 0_u32
                var ln    = 0_u32
                while ln < cnt
                {
                    if groupPtr(me.groupMem[ln])[cond] != 0
                    {
                        taken += 1
                    }

                    ln += 1
                }

                if taken == cnt or taken == 0
                {
                    let edge  = taken != 0 ? 2 : 4
                    let moves = code[pc + edge + 1]
                    if moves != 0
                    {
                        me.applyMoves(mod, ref me.groupMem[0], cnt, moves)
                    }

                    pc = code[pc + edge]
                }
                else
                {
                    // The lanes part ways: each one takes its own edge, then continues alone.
                    var ln = 0_u32
                    while ln < cnt
                    {
                        let edge  = groupPtr(me.groupMem[ln])[cond] != 0 ? 2 : 4
                        let moves = code[pc + edge + 1]
                        if moves != 0
                        {
                            me.applyMoves(mod, ref me.groupMem[ln], 1, moves)
                        }

                        lanes[index[ln]].pc = code[pc + edge]
                        ln += 1
                    }

                    me.meeting = code[pc + 6]
                    return true
                }

            case Ins.Switch:
                let cases   = code[pc + 2]
                var same    = true
                var target0 = 0_u32
                var ln      = 0_u32
                while ln < cnt
                {
                    let mem      = groupPtr(me.groupMem[ln])
                    let selector = mem[code[pc + 1]]
                    var target   = code[pc + 3]
                    var moves    = code[pc + 4]
                    for i in cases
                    {
                        let at = pc + 5 + i * 3
                        if code[at] == selector
                        {
                            target = code[at + 1]
                            moves  = code[at + 2]
                            break
                        }
                    }

                    if moves != 0
                    {
                        me.applyMoves(mod, ref me.groupMem[ln], 1, moves)
                    }

                    lanes[index[ln]].pc = target
                    if ln == 0
                    {
                        target0 = target
                    }
                    else if target != target0
                    {
                        same = false
                    }

                    ln += 1
                }

                if not same
                {
                    me.meeting = code[pc + 5 + cases * 3]
                    return true
                }

                pc = target0

            case Ins.Call:
                let argCount = code[pc + 3]
                var ln       = 0_u32
                while ln < cnt
                {
                    let lane = lanes + index[ln]
                    let mem  = groupPtr(me.groupMem[ln])
                    for i in argCount
                    {
                        let at = pc + 4 + i * 3
                        copyWords(mem + code[at], mem + code[at + 1], code[at + 2])
                    }

                    lane.retPc[lane.sp]  = pc + 4 + argCount * 3
                    lane.retDst[lane.sp] = code[pc + 2]
                    lane.sp              += 1
                    ln                   += 1
                }

                pc = code[pc + 1]

            case Ins.Ret:
                if lead.sp == 0
                {
                    var ln = 0_u32
                    while ln < cnt
                    {
                        let lane = lanes + index[ln]
                        lane.pc   = pc
                        lane.done = true
                        ln        += 1
                    }

                    return false
                }

                var ln = 0_u32
                while ln < cnt
                {
                    lanes[index[ln]].sp -= 1
                    ln += 1
                }

                pc = lead.retPc[lead.sp]

            case Ins.RetVal:
                if lead.sp == 0
                {
                    var ln = 0_u32
                    while ln < cnt
                    {
                        let lane = lanes + index[ln]
                        lane.pc   = pc
                        lane.done = true
                        ln        += 1
                    }

                    return false
                }

                var ln = 0_u32
                while ln < cnt
                {
                    let lane = lanes + index[ln]
                    lane.sp -= 1
                    let dst = lane.retDst[lane.sp]
                    if dst != NoValue
                    {
                        copyWords(groupPtr(me.groupMem[ln]) + dst, groupPtr(me.groupMem[ln]) + code[pc + 1], code[pc + 2])
                    }

                    ln += 1
                }

                pc = lead.retPc[lead.sp]

            case Ins.Demote:
                var ln = 0_u32
                while ln < cnt
                {
                    let lane = lanes + index[ln]

                    lane.helper    = true
                    lane.discarded = true
                    ln += 1
                }

                pc += 1

            case Ins.Terminate:
                var ln = 0_u32
                while ln < cnt
                {
                    let lane = lanes + index[ln]
                    lane.discarded = true
                    lane.pc        = pc
                    lane.done      = true
                    ln             += 1
                }

                return false

            case Ins.Barrier, Ins.Deriv, Ins.Subgroup, Ins.MeshTasks, Ins.MeshOutputs:
                var ln = 0_u32
                while ln < cnt
                {
                    let lane = lanes + index[ln]
                    lane.pc      = pc
                    lane.blocked = true
                    ln           += 1
                }

                return false

            case Ins.Img:
                if code[pc + ImgSync] != 0
                {
                    var ln = 0_u32
                    while ln < cnt
                    {
                        let lane = lanes + index[ln]
                        lane.pc      = pc
                        lane.blocked = true
                        ln           += 1
                    }

                    return false
                }

                var ln = 0_u32
                while ln < cnt
                {
                    execImage(mod, bindings, me, lanes + index[ln], NoValue, code + pc)
                    ln += 1
                }

                pc += ImgLen

            case Ins.RayQuery:
                var ln = 0_u32
                while ln < cnt
                {
                    me.execRay(mod, bindings, lanes + index[ln], code + pc)
                    ln += 1
                }

                pc += RayLen

            case Ins.Resolve:
                var ln = 0_u32
                while ln < cnt
                {
                    me.resolve(bindings, lanes + index[ln], code + pc)
                    ln += 1
                }

                pc += 4

            case Ins.AddrAdd:
                var ln = 0_u32
                while ln < cnt
                {
                    let mem = groupPtr(me.groupMem[ln])
                    set64(mem, code[pc + 1], get64(mem, code[pc + 2]) + cast #bit (u64, cast(s64, cast #bit (s32, code[pc + 3]))))
                    ln += 1
                }

                pc += 4

            case Ins.AddrMad:
                var ln = 0_u32
                while ln < cnt
                {
                    let mem   = groupPtr(me.groupMem[ln])
                    let bytes = cast(s64, cast #bit (s32, mem[code[pc + 3]])) * code[pc + 4]
                    set64(mem, code[pc + 1], get64(mem, code[pc + 2]) + cast #bit (u64, bytes))
                    ln += 1
                }

                pc += 5

            case Ins.TexelPtr:
                var ln = 0_u32
                while ln < cnt
                {
                    me.texelPointer(mod, bindings, lanes + index[ln], code + pc)
                    ln += 1
                }

                pc += 7

            case Ins.Check:
                if not me.checkFlow(mod, cnt, code + pc + 2)
                {
                    var ln = 0_u32
                    while ln < cnt
                    {
                        me.checkInstruction(mod, lanes + index[ln], code[pc + 1], pc + 2)
                        ln += 1
                    }
                }

                pc += 2

            case Ins.CheckIndex:
                var ln = 0_u32
                while ln < cnt
                {
                    me.checkIndex(mod, lanes + index[ln], code[pc + 1], code[pc + 2], code[pc + 3])
                    ln += 1
                }

                pc += 4

            case Ins.Typed:
                let size = code[pc + 1]
                let rec  = mod.typedInstruction(pc)
                var ln   = 0_u32
                while ln < cnt
                {
                    execTyped(lanes[index[ln]].mem.toSlice(), rec)
                    ln += 1
                }

                pc += size

            case Ins.IsHelper:
                var ln = 0_u32
                while ln < cnt
                {
                    groupPtr(me.groupMem[ln])[code[pc + 1]] = lanes[index[ln]].helper ? 1 : 0
                    ln += 1
                }

                pc += 2

            case Ins.Unset:
                var ln = 0_u32
                while ln < cnt
                {
                    markUnset(lanes + index[ln], code + pc)
                    ln += 1
                }

                pc += 3

            case Ins.InOrder:
                if me.unordered
                {
                    var ln = 0_u32
                    while ln < cnt
                    {
                        lanes[index[ln]].pc = pc
                        ln += 1
                    }

                    return false
                }

                pc += 1

            case Ins.Meet:
                var ln = 0_u32
                while ln < cnt
                {
                    lanes[index[ln]].pc = pc
                    ln += 1
                }

                return false

            default:
                var ln = 0_u32
                while ln < cnt
                {
                    let lane = lanes + index[ln]
                    lane.pc   = pc
                    lane.done = true
                    ln        += 1
                }

                return false
            }
        }

        return false
    }
}
