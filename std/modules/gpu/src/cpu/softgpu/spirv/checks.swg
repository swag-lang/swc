#global namespace SoftGpu.Spirv

using Swag, Core

// The checks of a checked module.
//
// The decoder puts an `Ins.Check` before every instruction of a checked program. It runs first,
// while the operands still hold their values: it reports what the instruction leaves undefined,
// then tells which bits of the result depend on a variable never set. An unchecked program holds
// no check, so none of this costs it anything.
//
// Every word of the invocation and workgroup memory has a mask of its bits that hold no value. A
// mask follows the value through copies and arithmetic, and is a fault only where it changes a
// branch, an address, a write that leaves the invocation, or an output.

// Returns a mask of every bit when `mask` holds any.
#[Swag.Inline]
func spread(mask: u32)->u32 => mask == 0 ? 0 : NoValue

// Returns the bits that hold no value in any of `count` words.
#[Swag.Inline]
func anyUnset(unset: [*] u32, first, count: u32)->u32
{
    var result = 0_u32
    for i in count
    {
        result |= unset[first + i]
    }

    return result
}

// Sets the masks of `count` words.
func fillUnset(unset: [*] u32, count: u32, mask: u32)
{
    for i in count
    {
        unset[i] = mask
    }
}

// Returns the bytes that a value spans in the explicit layout of a buffer.
func explicitSize(mod: *const Module, type, context: u32)->u64
{
    let info = ref mod.types[type]
    switch info.kind
    {
    case .Matrix:
        let stride = cast(u64, context & 0x7FFF_FFFF)
        if (context & 0x8000_0000) != 0
        {
            return stride * (mod.types[info.elem].count - 1) + info.count * info.elemBytes
        }

        return stride * (info.count - 1) + explicitSize(mod, info.elem, context)

    case .Array:
        return cast(u64, info.arrayStride) * (info.count - 1) + explicitSize(mod, info.elem, context)

    case .Struct:
        var size = 0_u64
        for i in info.count
        {
            let member = ref mod.members[info.first + i]
            let ctx    = layoutContext(member)
            size = Math.max(size, member.offset + explicitSize(mod, member.type, ctx))
        }

        return size

    case .Vector:

        // A column of a row-major matrix.
        if (context & 0x8000_0000) != 0
        {
            return cast(u64, context & 0x7FFF_FFFF) * (info.count - 1) + info.elemBytes
        }

        return cast(u64, info.words) * Math.min(info.elemBytes, 4)

    default:
        return cast(u64, info.words) * Math.min(info.elemBytes, 4)
    }
}

// Returns whether the result of a GLSL.std.450 instruction on floats is undefined for its arguments.
func outsideDomain(op: GlslOp, x, y, z: f32)->bool
{
    switch op
    {
    case GlslOp.Asin, GlslOp.Acos:     return Math.abs(x) > 1.0
    case GlslOp.Acosh:                 return x < 1.0
    case GlslOp.Atanh:                 return Math.abs(x) >= 1.0
    case GlslOp.Atan2:                 return x == 0.0 and y == 0.0
    case GlslOp.Pow:                   return x < 0.0 or (x == 0.0 and y <= 0.0)
    case GlslOp.Log, GlslOp.Log2:      return x <= 0.0
    case GlslOp.Sqrt:                  return x < 0.0
    case GlslOp.InverseSqrt:           return x <= 0.0
    case GlslOp.FClamp, GlslOp.NClamp: return y > z
    case GlslOp.SmoothStep:            return x >= y
    default:                           return false
    }
}

// Returns whether a GLSL.std.450 instruction mixes the components of its vectors.
func mixesComponents(op: GlslOp)->bool
{
    switch op
    {
    case GlslOp.MatrixInverse, GlslOp.Cross, GlslOp.Normalize,
         GlslOp.FaceForward, GlslOp.Reflect, GlslOp.Refract:
        return true

    default: return false
    }
}

impl Machine
{
    // Records a fault of the instruction that `lane` executes, and returns it when it is a new one.
    // A caller can supply its description as `detail`. A helper lane reports nothing.
    mtd report(mod: *const Module, lane: *Lane, kind: FaultKind, detail: string = "")->maybe *Fault
        where ends .faults
    {
        if lane.helper
        {
            return null
        }

        for ref fault in .faults where fault.site == lane.site and fault.kind == kind
        {
            fault.count += 1
            return null
        }

        let site = ref mod.sites[lane.site]
        var fault: Fault
        fault.kind       = kind
        fault.stage      = .stage
        fault.operation  = site.name()
        fault.detail     = detail
        fault.line       = site.line
        fault.invocation = lane.invocation
        fault.count      = 1
        fault.site       = lane.site
        if site.file != NoValue
        {
            fault.file = mod.files[site.file]
        }

        if site.line and site.file == mod.sourceFile
        {
            fault.source = mod.sourceLine(site.line)
        }

        .faults.add(#move fault)
        return .faults.backPtr()
    }

    // Reports a use of a value that was never set.
    mtd reportUnset(mod: *const Module, lane: *Lane, detail: string)
        where ends .faults
    {
        if let fault = .report(mod, lane, .Unset)
        {
            fault.detail = detail
        }
    }

    // Checks an index of an array, a vector or a matrix of `count` elements.
    mtd checkIndex(mod: *const Module, lane: *Lane, site, slot, count: u32)
        where ends .faults
    {
        lane.site = site
        let index = lane.mem[slot]
        if index < count or lane.unset[slot] != 0
        {
            return
        }

        if let fault = .report(mod, lane, .Index)
        {
            fault.detail = Format.toString("index % of % elements", cast #bit (s32, index), count)
        }
    }

    // Checks an access of `bytes` bytes through a pointer to a buffer or to the push constants.
    mtd checkRange(mod: *const Module, lane: *Lane, w0, w1: u32, bytes: u64)
        where ends .faults
    {
        var size = 0_u64
        discard .bytesOf(w0, ref size)
        if w1 + bytes <= size
        {
            return
        }

        if let fault = .report(mod, lane, .Index)
        {
            fault.detail = .nowhere != NoValue and (w0 >> 4) == .nowhere ? String.from("an address that no buffer holds") :
                           Format.toString("bytes % to % of a buffer of % bytes", w1, w1 + bytes - 1, size)
        }
    }

    // Returns the masks of the words that a pointer designates, or null for a buffer, whose content
    // always holds a value, and for an address outside the memory.
    mtd unsetAt(lane: *Lane, w0, w1, words: u32)->maybe [*] u32
        where result from me or lane
    {
        switch w0 & 15
        {
        case SpaceLocal:
            if cast(u64, w1) + words <= lane.unset.count
            {
                return lane.unset.storage() + w1
            }

        case SpaceShared:
            if cast(u64, w1) + words <= .sharedUnset.count
            {
                return .sharedUnset.storage() + w1
            }

        default:
            break
        }

        return null
    }

    // Checks a load of `words` words through the pointer at `p`, `bytes` of them in a buffer, and
    // writes the masks of the value to `dst`.
    mtd checkLoad(mod: *const Module, lane: *Lane, p, words: u32, bytes: u64, dst: [*] u32)
        where ends .faults
    {
        let mem = lane.mem.storage()
        if (lane.unset[p] | lane.unset[p + 1]) != 0
        {
            // The value read depends on the address: whoever uses it answers for it.
            fillUnset(dst, words, NoValue)
            return
        }

        let w0 = mem[p]
        let w1 = mem[p + 1]
        if (w0 & 15) == SpaceBuffer or (w0 & 15) == SpacePush
        {
            .checkRange(mod, lane, w0, w1, bytes)
        }

        if let source = .unsetAt(lane, w0, w1, words)
        {
            Memory.copy(dst, source, words * 4)
        }
        else
        {
            fillUnset(dst, words, 0)
        }
    }

    // Checks a store of `words` words through the pointer at `p`, `bytes` of them in a buffer, whose
    // value has the masks at `src`.
    mtd checkStore(mod: *const Module, lane: *Lane, p, words: u32, bytes: u64, src: [*] u32)
        where ends .faults
    {
        let mem = lane.mem.storage()
        if (lane.unset[p] | lane.unset[p + 1]) != 0
        {
            .reportUnset(mod, lane, "writes at an address that was never set")
            return
        }

        let w0 = mem[p]
        let w1 = mem[p + 1]
        if (w0 & 15) == SpaceBuffer or (w0 & 15) == SpacePush
        {
            .checkRange(mod, lane, w0, w1, bytes)
            if anyUnset(src, 0, words) != 0
            {
                .reportUnset(mod, lane, "writes a value that was never set to a buffer")
            }
        }
        else if let target = .unsetAt(lane, w0, w1, words)
        {
            Memory.copy(target, src, words * 4)
            if (w0 & 15) == SpaceShared and mod.meshRanges.count
            {
                .checkMeshWrite(mod, lane, w1, words)
            }
        }
    }

    // Checks an atomic on `words` words through the pointer at `p`.
    //
    // `operand` is the mask of its operands, `d` the first word of its result or `NoValue`.
    // `replaces` tells an exchange or a store, whose operand is the new value, and `writes` is unset for a load.
    mtd checkAtomic(mod: *const Module, lane: *Lane, d, p, words, operand: u32, replaces, writes: bool)
        where ends .faults
    {
        let unset = lane.unset.storage()
        if (unset[p] | unset[p + 1]) != 0
        {
            .reportUnset(mod, lane, "accesses an address that was never set")
            return
        }

        let w0     = lane.mem[p]
        let w1     = lane.mem[p + 1]
        let target = .unsetAt(lane, w0, w1, words)
        var old    = 0_u32
        if target != null
        {
            old = spread(anyUnset(target, 0, words))
            if writes and not lane.helper
            {
                fillUnset(target, words, replaces ? operand : old | operand)
            }
        }
        else if (w0 & 15) == SpaceBuffer
        {
            .checkRange(mod, lane, w0, w1, cast(u64, words) * 4)
            if operand != 0
            {
                .reportUnset(mod, lane, "writes a value that was never set to a buffer")
            }
        }

        else if (w0 & 15) == SpaceImage
        {
            old = .checkTexelAtomic(mod, lane, w1, operand)
        }

        if d != NoValue
        {
            fillUnset(unset + d, words, old)
        }
    }

    // Reports a division of integers by zero, or one whose quotient does not fit.
    mtd checkDivision(mod: *const Module, lane: *Lane, zero, overflow: bool)
        where ends .faults
    {
        if not zero and not overflow
        {
            return
        }

        if let fault = .report(mod, lane, .Division)
        {
            fault.detail = zero ? "divides by zero" : "divides the lowest integer by -1"
        }
    }

    // Reports a shift of a value of `width` bits by `amount`.
    mtd checkShift(mod: *const Module, lane: *Lane, amount: u64, width: u32)
        where ends .faults
    {
        if amount < width
        {
            return
        }

        if let fault = .report(mod, lane, .Shift)
        {
            fault.detail = Format.toString("shifts % %-bit value by %", width == 8 ? "an" : "a", width, amount)
        }
    }

    // Checks the bit field at `offset` and `count`, two slots, and returns whether one is unset.
    mtd checkBitField(mod: *const Module, lane: *Lane, offset, count: u32)->bool
        where ends .faults
    {
        if (lane.unset[offset] | lane.unset[count]) != 0
        {
            return true
        }

        let first = lane.mem[offset]
        let width = lane.mem[count]
        if cast(u64, first) + width > 32
        {
            if let fault = .report(mod, lane, .Shift)
            {
                fault.detail = Format.toString("% bits from bit % of a 32-bit value", width, first)
            }
        }

        return false
    }

    // Applies the moves of a branch edge to the masks of a lane.
    mtd moveUnset(mod: *const Module, unset: [*] u32, index: u32)
    {
        let memory = cast(u64, cast(*void, unset))
        .applyMoves(mod, ref memory, 1, index)
    }

    // Writes the masks of the results of an instruction that can only pass on values that were never
    // set, for `count` lanes. Returns false for another one, left to `checkInstruction`.
    //
    // These make most of a program, so they are apart from the checks that need more.
    #[Swag.NoInline, Swag.Safety(.All, false)]
    mtd checkFlow(mod: *const Module, count: u32, rec: [*] u32)->bool
    {
        let ins = cast(Ins, rec[0])
        let d   = rec[1]
        let a   = rec[2]
        if ins == Ins.Br
        {
            if a != 0
            {
                .applyMoves(mod, ref .groupUnset[0], count, a)
            }

            return true
        }

        // The kind is chosen once for the group: each case walks the lanes itself.
        let b = rec[3]
        switch ins
        {
        case Ins.Copy1:
            for lane in count
            {
                let unset = groupPtr(.groupUnset[lane])
                unset[d] = unset[a]
            }

        case Ins.Copy, Ins.Not, Ins.FNeg:
            for lane in count
            {
                let unset = groupPtr(.groupUnset[lane])
                for i in b
                {
                    unset[d + i] = unset[a + i]
                }
            }

        case Ins.Select:
            for lane in count
            {
                let mem   = groupPtr(.groupMem[lane])
                let unset = groupPtr(.groupUnset[lane])
                let x    = rec[3]
                let y    = rec[4]
                let step = rec[6]
                for i in rec[5]
                {
                    if unset[a + i * step] == 0
                    {
                        unset[d + i] = mem[a + i * step] != 0 ? unset[x + i] : unset[y + i]
                    }
                    else
                    {
                        let same = (unset[x + i] | unset[y + i]) == 0 and mem[x + i] == mem[y + i]
                        unset[d + i] = same ? 0 : NoValue
                    }
                }
            }

        case Ins.VecScalar:
            for lane in count
            {
                let unset = groupPtr(.groupUnset[lane])
                for i in rec[4]
                {
                    unset[d + i] = spread(unset[a + i] | unset[b])
                }
            }

        case Ins.MatVec:
            for lane in count
            {
                let unset = groupPtr(.groupUnset[lane])
                let cols = rec[4]
                let rows = rec[5]
                for r in rows
                {
                    var mask = anyUnset(unset, b, cols)
                    for c in cols
                    {
                        mask |= unset[a + c * rows + r]
                    }

                    unset[d + r] = spread(mask)
                }
            }

        case Ins.Dot:
            for lane in count
            {
                let unset = groupPtr(.groupUnset[lane])
                unset[d] = spread(anyUnset(unset, a, rec[4]) | anyUnset(unset, b, rec[4]))
            }

        case Ins.IAdd, Ins.ISub, Ins.FAdd to Ins.FDiv, Ins.IEq to Ins.FUnordered:
            for lane in count
            {
                let unset = groupPtr(.groupUnset[lane])
                for i in rec[4]
                {
                    unset[d + i] = spread(unset[a + i] | unset[b + i])
                }
            }

        case Ins.SNeg, Ins.LNot to Ins.SignBit:
            for lane in count
            {
                let unset = groupPtr(.groupUnset[lane])
                for i in b
                {
                    unset[d + i] = spread(unset[a + i])
                }
            }

        default:
            return false
        }

        return true
    }

    // Checks the decoded instruction at `at`, and writes the masks of its results.
    #[Swag.Safety(.All, false)]
    mtd checkInstruction(mod: *const Module, lane: *Lane, site, at: u32)
        where ends .faults
        where ends lane.queries
    {
        let rec   = mod.code.storage() + at
        let mem   = lane.mem.storage()
        let memf  = asF32(mem)
        let unset = lane.unset.storage()
        let ins   = cast(Ins, rec[0])
        let d     = rec[1]
        let a     = rec[2]
        let b     = rec[3]
        lane.site = site
        switch ins
        {
        case Ins.UDiv, Ins.UMod, Ins.SDiv, Ins.SRem, Ins.SMod:
            let signed = ins != Ins.UDiv and ins != Ins.UMod
            for i in rec[4]
            {
                let mask = unset[a + i] | unset[b + i]
                if mask == 0
                {
                    let y = mem[b + i]
                    .checkDivision(mod, lane, y == 0, signed and y == NoValue and mem[a + i] == 0x8000_0000)
                }

                unset[d + i] = spread(mask)
            }

        case Ins.FRem, Ins.FMod:
            for i in rec[4]
            {
                if unset[b + i] == 0
                {
                    .checkDivision(mod, lane, memf[b + i] == 0.0, false)
                }

                unset[d + i] = spread(unset[a + i] | unset[b + i])
            }

        case Ins.Shl, Ins.ShrL, Ins.ShrA:
            for i in rec[4]
            {
                if unset[b + i] != 0
                {
                    unset[d + i] = NoValue
                    continue
                }

                let amount = mem[b + i] & 31
                let mask   = unset[a + i]
                .checkShift(mod, lane, mem[b + i], 32)
                switch ins
                {
                case Ins.Shl:  unset[d + i] = mask << amount
                case Ins.ShrL: unset[d + i] = mask >> amount
                default:       unset[d + i] = cast #bit (u32, cast #bit (s32, mask) >> amount)
                }
            }

        case Ins.And:

            // A zero on one side settles the bit, whatever the other holds.
            for i in rec[4]
            {
                let ua = unset[a + i]
                let ub = unset[b + i]
                unset[d + i] = (ua & ub) | (ua & mem[b + i]) | (ub & mem[a + i])
            }

        case Ins.Or:

            // A one on one side settles the bit. A boolean only has the lowest one.
            let bits = mod.sites[site].opcode == cast(u32, SpvOp.LogicalOr) ? 1 : NoValue
            for i in rec[4]
            {
                let ua = unset[a + i]
                let ub = unset[b + i]
                unset[d + i] = ((ua & ub) | (ua & ~mem[b + i]) | (ub & ~mem[a + i])) & bits
            }

        case Ins.Xor:
            for i in rec[4]
            {
                unset[d + i] = unset[a + i] | unset[b + i]
            }

        case Ins.IMul:
            for i in rec[4]
            {
                let zero = (unset[a + i] == 0 and mem[a + i] == 0) or (unset[b + i] == 0 and mem[b + i] == 0)
                unset[d + i] = zero ? 0 : spread(unset[a + i] | unset[b + i])
            }

        case Ins.IAddCarry, Ins.ISubBorrow, Ins.UMulExt, Ins.SMulExt:
            let n = rec[4]
            for i in n
            {
                let mask = spread(unset[a + i] | unset[b + i])
                unset[d + i]     = mask
                unset[d + n + i] = mask
            }

        case Ins.AnyOf, Ins.AllOf:

            // One component that holds a value can settle the result.
            var mask    = 0_u32
            var settled = false
            for i in b
            {
                mask    |= unset[a + i]
                settled = settled or (unset[a + i] == 0 and (mem[a + i] != 0) == (ins == Ins.AnyOf))
            }

            unset[d] = settled ? 0 : spread(mask)

        case Ins.BitInsert:
            if .checkBitField(mod, lane, rec[4], rec[5])
            {
                fillUnset(unset + d, rec[6], NoValue)
                return
            }

            let offset = mem[rec[4]]
            let count  = mem[rec[5]]
            let inside = count != 0 and cast(u64, offset) + count <= 32
            let field  = not inside ? 0_u32 : (count == 32 ? NoValue : ((1_u32 << count) - 1) << offset)
            for i in rec[6]
            {
                unset[d + i] = (unset[a + i] & ~field) | ((unset[b + i] << (offset & 31)) & field)
            }

        case Ins.BitExtractS, Ins.BitExtractU:
            if .checkBitField(mod, lane, rec[3], rec[4])
            {
                fillUnset(unset + d, rec[5], NoValue)
                return
            }

            for i in rec[5]
            {
                unset[d + i] = spread(unset[a + i])
            }

        case Ins.VecMat:
            let rows = rec[5]
            let mask = anyUnset(unset, a, rows)
            for c in rec[4]
            {
                unset[d + c] = spread(mask | anyUnset(unset, b + c * rows, rows))
            }

        case Ins.MatMat:
            let aCols = rec[4]
            let aRows = rec[5]
            for c in rec[6]
            {
                for r in aRows
                {
                    var mask = anyUnset(unset, b + c * aCols, aCols)
                    for k in aCols
                    {
                        mask |= unset[a + k * aRows + r]
                    }

                    unset[d + c * aRows + r] = spread(mask)
                }
            }

        case Ins.Outer:
            let rows = rec[4]
            for c in rec[5]
            {
                for r in rows
                {
                    unset[d + c * rows + r] = spread(unset[a + r] | unset[b + c])
                }
            }

        case Ins.Transpose:
            let cols = rec[3]
            let rows = rec[4]
            for c in cols
            {
                for r in rows
                {
                    unset[d + r * cols + c] = unset[a + c * rows + r]
                }
            }

        case Ins.ExtractDyn:
            .checkIndex(mod, lane, site, b, rec[4])
            unset[d] = unset[b] != 0 ? NoValue : (mem[b] < rec[4] ? unset[a + mem[b]] : 0)

        case Ins.InsertDyn:
            let index = rec[4]
            let n     = rec[5]
            .checkIndex(mod, lane, site, index, n)
            for i in n
            {
                unset[d + i] = unset[index] != 0 ? NoValue : (mem[index] == i ? unset[b] : unset[a + i])
            }

        case Ins.LoadW, Ins.LoadB, Ins.LoadD:
            .checkLoad(mod, lane, a, b, cast(u64, b) * 4, unset + d)

        case Ins.LoadX:
            .checkLoad(mod, lane, a, mod.types[b].words, explicitSize(mod, b, rec[4]), unset + d)

        case Ins.StoreW, Ins.StoreB:
            .checkStore(mod, lane, d, b, cast(u64, b) * 4, unset + a)

        case Ins.StoreX:
            .checkStore(mod, lane, d, mod.types[b].words, explicitSize(mod, b, rec[4]), unset + a)

        case Ins.CopyMem:
            let words   = mod.types[b].words
            let compact = cast(u64, words) * 4
            let tmp     = .tmpUnset.storage()
            .checkLoad(mod, lane, a, words, rec[7] != 0 ? explicitSize(mod, b, rec[5]) : compact, tmp)
            .checkStore(mod, lane, d, words, rec[6] != 0 ? explicitSize(mod, b, rec[4]) : compact, tmp)

        case Ins.PtrAdd:
            .checkMovedPointer(mod, lane, a, b)
            unset[d]     = unset[a]
            unset[d + 1] = unset[a + 1]

        case Ins.PtrMad:
            if (unset[a + 1] | unset[b]) == 0
            {
                .checkMovedPointer(mod, lane, a, mem[b] * rec[4])
            }

            unset[d]     = unset[a]
            unset[d + 1] = spread(unset[a + 1] | unset[b])

        case Ins.DescBuf, Ins.DescIdx:
            unset[d]     = spread(unset[b])
            unset[d + 1] = spread(unset[b])

        case Ins.ArrayLen:
            unset[d] = spread(unset[a] | unset[a + 1])

        case Ins.AtomicAdd, Ins.AtomicSub, Ins.AtomicSMin, Ins.AtomicSMax,
             Ins.AtomicUMin, Ins.AtomicUMax, Ins.AtomicAnd, Ins.AtomicOr, Ins.AtomicXor:
            .checkAtomic(mod, lane, d, a, 1, spread(unset[b]), false, true)

        case Ins.AtomicExch:
            .checkAtomic(mod, lane, d, a, 1, spread(unset[b]), true, true)

        case Ins.AtomicCas:
            .checkAtomic(mod, lane, d, a, 1, spread(unset[b] | unset[rec[4]]), false, true)

        case Ins.AtomicLoad:
            .checkAtomic(mod, lane, d, a, 1, 0, false, false)

        case Ins.AtomicStore:
            .checkAtomic(mod, lane, NoValue, d, 1, spread(unset[a]), true, true)

        case Ins.AtomicInc, Ins.AtomicDec:
            .checkAtomic(mod, lane, d, a, 1, 0, false, true)

        case Ins.Int64:
            .checkInt64(mod, lane, rec)

        case Ins.Atomic64:
            let kind    = cast(Atomic64Kind, rec[1])
            var operand = 0_u32
            if kind != Atomic64Kind.Inc and kind != Atomic64Kind.Dec and kind != Atomic64Kind.Load
            {
                operand = anyUnset(unset, rec[4], 2)
            }

            if kind == Atomic64Kind.Cas
            {
                operand |= anyUnset(unset, rec[5], 2)
            }

            let stores = kind == Atomic64Kind.Store
            .checkAtomic(mod, lane, stores ? NoValue : a, b, 2, spread(operand), stores or kind == Atomic64Kind.Exch, kind != Atomic64Kind.Load)

        case Ins.ExtInst:
            .checkExtInst(mod, lane, rec)

        case Ins.Typed:
            .checkTyped(mod, lane, mod.typedInstruction(at))

        case Ins.BrCond:
            if unset[d] != 0
            {
                .reportUnset(mod, lane, "branches on a value that was never set")
            }

            let moves = rec[mem[d] != 0 ? 3 : 5]
            if moves != 0
            {
                .moveUnset(mod, unset, moves)
            }

        case Ins.Switch:
            if unset[d] != 0
            {
                .reportUnset(mod, lane, "branches on a value that was never set")
            }

            var moves = rec[4]
            for i in a
            {
                if rec[5 + i * 3] == mem[d]
                {
                    moves = rec[7 + i * 3]
                    break
                }
            }

            if moves != 0
            {
                .moveUnset(mod, unset, moves)
            }

        case Ins.Call:
            for i in b
            {
                let at = 4 + i * 3
                Memory.copy(unset + rec[at], unset + rec[at + 1], rec[at + 2] * 4)
            }

        case Ins.RetVal:
            if lane.sp != 0 and lane.retDst[lane.sp - 1] != NoValue
            {
                Memory.copy(unset + lane.retDst[lane.sp - 1], unset + d, a * 4)
            }

        case Ins.Demote:

            // A demoted lane goes on as a helper. A killed one stops there, although the
            // interpreter runs it on to feed the derivatives of its neighbors.
            lane.killed = mod.sites[site].opcode != cast(u32, SpvOp.DemoteToHelperInvocation)

        case Ins.Terminate:
            lane.killed = true

        case Ins.Img:
            .checkImage(mod, lane, rec)

        case Ins.RayQuery:
            .checkRay(mod, lane, rec)

        case Ins.IsHelper:
            unset[d] = 0

        case Ins.Resolve:
            .checkResolve(mod, lane, rec)

        case Ins.AddrAdd:
            fillUnset(unset + d, 2, spread(anyUnset(unset, a, 2)))

        case Ins.AddrMad:
            fillUnset(unset + d, 2, spread(anyUnset(unset, a, 2) | unset[b]))

        case Ins.TexelPtr:
            let used = anyUnset(unset, a, 2) | anyUnset(unset, b, rec[4]) | unset[rec[5]]
            fillUnset(unset + d, 2, spread(used))

        default:
            break
        }
    }

    // Checks an `Ins.Int64` instruction, `[op, sub, d, a, b, lanes, bStride]`.
    mtd checkInt64(mod: *const Module, lane: *Lane, rec: [*] u32)
        where ends .faults
    {
        let op     = cast(Wide, rec[1])
        let d      = rec[2]
        let a      = rec[3]
        let b      = rec[4]
        let bStep  = rec[6]
        let mem    = lane.mem.storage()
        let unset  = lane.unset.storage()
        let narrow = op == Wide.ZeroExtend or op == Wide.SignExtend or op == Wide.FToS or op == Wide.FToU
        let unary  = narrow or
                     op == Wide.Neg or
                     op == Wide.SAbs or
                     op == Wide.SSign or
                     op == Wide.BitCount or
                     op == Wide.Truncate or
                     op == Wide.SToF or
                     op == Wide.UToF
        let compare = op >= Wide.IEq and op <= Wide.SLe
        let short   = compare or op == Wide.BitCount or op == Wide.Truncate or op == Wide.SToF or op == Wide.UToF
        for i in rec[5]
        {
            var mask = narrow ? unset[a + i] : anyUnset(unset, a + i * 2, 2)
            if not unary
            {
                mask |= anyUnset(unset, b + i * bStep, bStep)
            }

            if mask == 0
            {
                switch op
                {
                case Wide.UDiv, Wide.UMod, Wide.SDiv, Wide.SRem, Wide.SMod:
                    let y      = get64(mem, b + i * bStep)
                    let signed = op != Wide.UDiv and op != Wide.UMod
                    .checkDivision(mod, lane, y == 0, signed and y == Swag.U64.Max and get64(mem, a + i * 2) == 0x8000_0000_0000_0000)

                case Wide.Shl, Wide.ShrL, Wide.ShrA:
                    .checkShift(mod, lane, bStep == 2 ? get64(mem, b + i * 2) : mem[b + i], 64)

                default:
                    break
                }
            }

            if short
            {
                unset[d + i] = spread(mask)
            }
            else
            {
                fillUnset(unset + d + i * 2, 2, spread(mask))
            }
        }
    }

    // Checks an `Ins.ExtInst` instruction, `[op, d, glslOp, resultWords, argCount, (slot, words)*]`.
    mtd checkExtInst(mod: *const Module, lane: *Lane, rec: [*] u32)
        where ends .faults
    {
        let op    = cast(GlslOp, rec[2])
        let mem   = lane.mem.storage()
        let memf  = asF32(mem)
        let unset = lane.unset.storage()
        let d     = rec[1]
        let n     = rec[3]
        let args  = rec[4]

        if op >= GlslOp.InterpolateAtCentroid and op <= GlslOp.InterpolateAtOffset
        {
            .checkInterpolation(mod, lane, rec)
            return
        }

        // The second argument of these two is the pointer that takes half of the result.
        if op == GlslOp.Modf or op == GlslOp.Frexp
        {
            let tmp = .tmpUnset.storage()
            for i in n
            {
                tmp[i]       = spread(unset[rec[5] + i])
                unset[d + i] = tmp[i]
            }

            .checkStore(mod, lane, rec[7], n, cast(u64, n) * 4, tmp)
            return
        }

        var whole = mixesComponents(op)
        for k in args
        {
            whole = whole or rec[6 + k * 2] != n
        }

        if whole
        {
            var mask = 0_u32
            for k in args
            {
                mask |= anyUnset(unset, rec[5 + k * 2], rec[6 + k * 2])
            }

            fillUnset(unset + d, n, spread(mask))
            if op == GlslOp.MatrixInverse and mask == 0
            {
                let m = memf + rec[5]
                let w = rec[6]
                let determinant = w == 16 ? determinant4(m) : (w == 9 ? determinant3(m) : diff2(m[0], m[3], m[2], m[1]))
                if determinant == 0.0
                {
                    if let fault = .report(mod, lane, .Domain)
                    {
                        fault.detail = "inverts a matrix that has no inverse"
                    }
                }
            }

            return
        }

        for i in n
        {
            var slots: [3] u32
            var mask = 0_u32
            for k in Math.min(args, 3)
            {
                slots[k] = rec[5 + k * 2] + i
                mask     |= unset[slots[k]]
            }

            unset[d + i] = spread(mask)
            if mask != 0
            {
                continue
            }

            var outside = false
            switch op
            {
            case GlslOp.UClamp: outside = mem[slots[1]] > mem[slots[2]]
            case GlslOp.SClamp: outside = cast #bit (s32, mem[slots[1]]) > cast #bit (s32, mem[slots[2]])
            case GlslOp.Ldexp:  outside = cast #bit (s32, mem[slots[1]]) > 128
            default: outside = outsideDomain(op, memf[slots[0]], memf[slots[1]], memf[slots[2]])
            }

            if not outside
            {
                continue
            }

            if let fault = .report(mod, lane, .Domain)
            {
                let integers = op == GlslOp.UClamp or op == GlslOp.SClamp
                fault.detail = args > 1 ? "arguments " : "argument "
                for k in args
                {
                    if k
                    {
                        fault.detail += ", "
                    }

                    if op == GlslOp.UClamp
                    {
                        fault.detail += Format.toString("%", mem[slots[k]])
                    }
                    else if integers or (op == GlslOp.Ldexp and k == 1)
                    {
                        fault.detail += Format.toString("%", cast #bit (s32, mem[slots[k]]))
                    }
                    else
                    {
                        fault.detail += Format.toString("%", memf[slots[k]])
                    }
                }

                fault.detail += " outside its domain"
            }
        }
    }

    // Checks an image instruction, see imageops.swg. The coordinates of the neighbors that an
    // implicit level of detail reads are those of [[Gpu.SoftGpu.Spirv.Machine.checkQuad]].
    mtd checkImage(mod: *const Module, lane: *Lane, rec: [*] u32)
        where ends .faults
    {
        let unset    = lane.unset.storage()
        let op       = cast(SpvOp, rec[ImgSpvOp])
        let handle   = ref mod.types[rec[ImgImageType]]
        let combined = handle.kind == .SampledImage
        let image    = combined ? ref mod.types[handle.elem] : handle
        let dims     = dimensionComponents(image.imageDim)
        var mask     = anyUnset(unset, rec[ImgImage], combined ? 4 : 2)

        // The coordinate can carry components that the image does not read.
        if rec[ImgCoord] != NoValue
        {
            mask |= anyUnset(unset, rec[ImgCoord], Math.min(rec[ImgCoordWords], dims + (image.imageArrayed != 0 ? 1 : 0)))
            if op == SpvOp.ImageSampleProjImplicitLod or
               op == SpvOp.ImageSampleProjExplicitLod or
               op == SpvOp.ImageSampleProjDrefImplicitLod or
               op == SpvOp.ImageSampleProjDrefExplicitLod
            {
                mask |= unset[rec[ImgCoord] + rec[ImgCoordWords] - 1]
            }
        }

        let single = [rec[ImgDref], rec[ImgComponent], rec[ImgBias], rec[ImgLod], rec[ImgSample], rec[ImgMinLod]]
        for slot in single where slot != NoValue
        {
            mask |= unset[slot]
        }

        if rec[ImgGradX] != NoValue
        {
            mask |= anyUnset(unset, rec[ImgGradX], dims) | anyUnset(unset, rec[ImgGradY], dims)
        }

        let offsets = [rec[ImgOffset], rec[ImgConstOffset]]
        for slot in offsets where slot != NoValue
        {
            mask |= anyUnset(unset, slot, rec[ImgOffsetWords])
        }

        if op != SpvOp.ImageWrite
        {
            fillUnset(unset + rec[ImgDst], rec[ImgDstWords], spread(mask))
            return
        }

        if mask != 0
        {
            .reportUnset(mod, lane, "writes at an address that was never set")
        }
        else if anyUnset(unset, rec[ImgTexel], Math.min(rec[ImgDstWords], imageChannels(image.imageFormat))) != 0
        {
            .reportUnset(mod, lane, "writes a value that was never set to an image")
        }
    }

    // Checks an instruction at `pc` that reads the values of the four lanes of a quad.
    //
    // Its result depends on every lane, and is undefined when one of them took another path.
    mtd checkQuad(mod: *const Module, pc: u32)
        where ends .faults
    {
        let rec = mod.code.storage() + pc
        let ins = cast(Ins, rec[0])
        if not .quad or (ins != Ins.Deriv and ins != Ins.Img)
        {
            return
        }

        var reached = 0_u32
        for ref lane in .lanes where lane.blocked and lane.pc == pc and not lane.killed
        {
            reached += 1
        }

        if reached != 4
        {
            for ref lane in .lanes where lane.blocked and lane.pc == pc and not lane.killed and not lane.helper
            {
                if let fault = .report(mod, lane, .Derivative)
                {
                    fault.detail = Format.toString("reached by % of the 4 lanes of the quad", reached)
                }

                break
            }
        }

        // One lane without a value leaves the result of the others without one.
        let derivative = ins == Ins.Deriv
        let first      = derivative ? rec[2] : rec[ImgCoord]
        let words      = derivative ? rec[3] : 1
        for i in words
        {
            var mask = 0_u32
            for ref lane in .lanes where lane.blocked and lane.pc == pc and not lane.killed
            {
                mask |= derivative ? lane.unset[first + i] : lane.unset[rec[ImgDst]]
            }

            for ref lane in .lanes where lane.blocked and lane.pc == pc
            {
                if derivative
                {
                    lane.unset[rec[1] + i] = spread(mask)
                }
                else if mask != 0
                {
                    fillUnset(lane.unset.storage() + rec[ImgDst], rec[ImgDstWords], NoValue)
                }
            }
        }
    }

    // Reports the outputs that the lanes of a finished run leave without a value.
    //
    // A built-in that a shader declares without writing it only counts when the pipeline reads it.
    mtd checkOutputs(mod: *const Module, entry: *const EntryPoint)
        where ends .faults
    {
        for l in .laneCount
        {
            let lane = ref .lanes[l]
            if lane.helper or lane.killed
            {
                continue
            }

            for ref leaf in entry.leaves where leaf.output
            {
                switch leaf.builtIn
                {
                case NoValue, cast(u32, SpvBuiltIn.Position),
                     cast(u32, SpvBuiltIn.FragDepth), cast(u32, SpvBuiltIn.SampleMask),
                     cast(u32, SpvBuiltIn.Layer), cast(u32, SpvBuiltIn.ViewportIndex):
                    break

                default: continue
                }

                for i in leaf.words where lane.unset[leaf.slot + i] != 0
                {
                    if let fault = .report(mod, lane, .Unset)
                    {
                        fault.detail = leaf.builtIn == NoValue ?
                                       Format.toString("ends without a value in component % of output location %", leaf.component + i, leaf.location) :
                                       Format.toString("ends without a value in component % of its % output", i, builtInName(leaf.builtIn))
                    }

                    break
                }
            }
        }
    }
}
