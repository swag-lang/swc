#global namespace SoftGpu.Spirv
#global #[Swag.StrictFloat]

using Swag, Core

// Subgroup operations.
//
// A subgroup has [[Prism.SoftGpu.Spirv.SubgroupSize]] invocations in every stage. In a workgroup they
// are the ones of consecutive local indices, so the last subgroup is partial when the workgroup size
// is not a multiple of that. In a fragment shader the subgroup is the quad, with the lanes of
// [[Prism.SoftGpu.Spirv.FragmentQuad]] in order. A vertex is alone in its subgroup. A quad of a
// quad operation is therefore always the whole subgroup.
//
// An operation gathers the invocations that execute the same dynamic instance of it: the same
// instruction, in the same call, in the same iteration of every loop around it. Those that took the two
// sides of a branch meet again at its merge block. A module that uses subgroups decodes its loops with a
// counter, and the scheduler releases the invocations that are the furthest behind first.
//
// A helper invocation gets the result of an operation without taking part in it, unless its whole
// subgroup, or its cluster, has only helpers. A shuffle, a broadcast or a quad operation can still
// read its value.
//
// `Ins.Subgroup` is `[op, opcode, d, v, words, kind, group, operand, cluster]`: `v` is the value,
// `kind` the `ScalarKind` of its components, `group` the SPIR-V group operation, `operand` the slot of
// an invocation, an index or a distance, and `cluster` the size of a cluster or zero.

// Number of invocations of a subgroup, the value of `SubgroupSize`.
public const SubgroupSize = 4_u32

// Number of words of an `Ins.Subgroup` instruction.
const SubgroupLen = 9

// Group operations of SPIR-V.
const GroupReduce    = 0_u32
const GroupInclusive = 1_u32
const GroupExclusive = 2_u32
const GroupClustered = 3_u32

// A loop of the decoded program, listed after the loops that contain it.
struct LoopInfo
{
    first:   u32     // First code position of its header.
    end:     u32     // Position of its merge block, the label while its function is being decoded.
    slot:    u32     // Word that counts the iterations.
    countAt: u32     // Position of the word that holds the number of loops inside it.
    closed:  bool
}

impl Decoder
{
    // Reserves the counters of the loops of the function at `at`, and clears them at its entry.
    mtd beginLoops(at: u32)
        where ends any Module.code
        where ends any Module.sites
        where ends any Module.template
    {
        if not .mod.tangled
        {
            return
        }

        var count = 0_u32
        var pos   = at
        while (.words[pos] & 0xFFFF) != cast(u32, SpvOp.FunctionEnd)
        {
            if (.words[pos] & 0xFFFF) == cast(u32, SpvOp.LoopMerge)
            {
                count += 1
            }

            pos += .words[pos] >> 16
        }

        .firstLoop = cast(u32, .mod.loops.count)
        .loopSlots = .alloc(count)
        if count != 0
        {
            .emitTyped(.LoopReset, [.loopSlots, count])
        }
    }

    // Closes the loops that merge at the block at `at`, and counts an iteration when it is a loop header.
    mtd enterLoopBlock(at: u32)
        where ends any Module.code
        where ends any Module.loops
        where ends any Module.sites
    {
        let label = .word(at, 1)
        for i in .firstLoop until cast(u32, .mod.loops.count)
        {
            let loop = ref .mod.loops[i]
            if not loop.closed and loop.end == label
            {
                loop.closed = true
                .mod.code[loop.countAt] = cast(u32, .mod.loops.count) - i - 1
            }
        }

        var pos = at + (.words[at] >> 16)
        while true
        {
            let opcode = .words[pos] & 0xFFFF
            if opcode == cast(u32, SpvOp.LoopMerge)
            {
                break
            }

            if opcode == cast(u32, SpvOp.Label) or opcode == cast(u32, SpvOp.FunctionEnd)
            {
                return
            }

            pos += .words[pos] >> 16
        }

        let first = cast(u32, .mod.code.count)
        let slot  = .loopSlots + cast(u32, .mod.loops.count) - .firstLoop
        .emitTyped(.LoopCount, [slot, 0])
        .mod.loops.add({first: first, end: .word(pos, 1), slot: slot, countAt: cast(u32, .mod.code.count) - 1})
    }

    // Resolves the ends of the loops of a function, whose labels have their positions.
    //
    // The position of an invocation tells how far it went only when the blocks come in the order that
    // they run in, so a branch may go back to nothing but the header of a loop.
    mtd endLoops() fail
    {
        if not .mod.tangled
        {
            return
        }

        for i in .firstLoop until cast(u32, .mod.loops.count)
        {
            .mod.loops[i].end = .ids[.mod.loops[i].end].index
        }

        for patch in .patches where .ids[patch.label].index <= patch.at
        {
            var header = false
            for i in .firstLoop until cast(u32, .mod.loops.count)
            {
                let loop = ref .mod.loops[i]
                header = header or (loop.first == .ids[patch.label].index and patch.at < loop.end)
            }

            if not header
            {
                fail reject("unsupported order of blocks in a module that uses subgroups")
            }
        }
    }

    // Emits a subgroup operation, and returns whether `opcode` is one.
    mtd emitSubgroup(at, len: u32, opcode: SpvOp)->bool fail
        where ends any Module.code
        where ends any Module.sites
    {
        let rotate = opcode == SpvOp.GroupNonUniformRotateKHR
        if not rotate and (opcode < SpvOp.GroupNonUniformElect or opcode > SpvOp.GroupNonUniformQuadSwap)
        {
            return false
        }

        if not .mod.tangled
        {
            fail reject("invalid SPIR-V: a subgroup operation without its SPIR-V capability")
        }

        if .ids[.word(at, 3)].cv != 3
        {
            fail reject("unsupported scope of a group operation (only Subgroup is executed)")
        }

        var value   = NoValue
        var group   = GroupReduce
        var operand = NoValue
        var cluster = 0_u32
        switch opcode
        {
        case SpvOp.GroupNonUniformElect:
            break

        case SpvOp.GroupNonUniformBroadcast, SpvOp.GroupNonUniformBallotBitExtract,
             SpvOp.GroupNonUniformShuffle, SpvOp.GroupNonUniformShuffleXor,
             SpvOp.GroupNonUniformShuffleUp, SpvOp.GroupNonUniformShuffleDown,
             SpvOp.GroupNonUniformQuadBroadcast,
             SpvOp.GroupNonUniformQuadSwap, SpvOp.GroupNonUniformRotateKHR:
            value   = .word(at, 4)
            operand = .operand(at, 5)
            if len > 6
            {
                cluster = .ids[.word(at, 6)].cv
            }

        case SpvOp.GroupNonUniformBallotBitCount, SpvOp.GroupNonUniformIAdd,
             SpvOp.GroupNonUniformFAdd, SpvOp.GroupNonUniformIMul, SpvOp.GroupNonUniformFMul,
             SpvOp.GroupNonUniformSMin, SpvOp.GroupNonUniformUMin, SpvOp.GroupNonUniformFMin,
             SpvOp.GroupNonUniformSMax, SpvOp.GroupNonUniformUMax, SpvOp.GroupNonUniformFMax,
             SpvOp.GroupNonUniformBitwiseAnd, SpvOp.GroupNonUniformBitwiseOr,
             SpvOp.GroupNonUniformBitwiseXor, SpvOp.GroupNonUniformLogicalAnd,
             SpvOp.GroupNonUniformLogicalOr, SpvOp.GroupNonUniformLogicalXor:
            group = .word(at, 4)
            value = .word(at, 5)
            if group > GroupClustered
            {
                fail reject("unsupported group operation of a subgroup (only Reduce, InclusiveScan, ExclusiveScan and ClusteredReduce are executed)")
            }

            if group == GroupClustered
            {
                cluster = .ids[.word(at, 6)].cv
            }

        default:
            value = .word(at, 4)
        }

        if (group == GroupClustered or (rotate and len > 6)) and
           cluster != 1 and
           cluster != 2 and
           cluster != 4
        {
            fail rejection(Format.toString("unsupported cluster of % invocations (a subgroup has %)", cluster, SubgroupSize))
        }

        var kind = value == NoValue ? ScalarKind.None : .valueKind(value)
        if isIntegerKind(kind)
        {
            // The instruction, not the type, tells the sign.
            kind = integerKind(scalarBits(kind), opcode == SpvOp.GroupNonUniformSMin or opcode == SpvOp.GroupNonUniformSMax)
        }

        .emitIns(.Subgroup, [cast(u32, opcode), .operand(at, 2), value == NoValue ? 0 : .slotOf(value),
                             value == NoValue ? 0 : .wordsOfValue(value), cast(u32, kind), group, operand, cluster])
        return true
    }
}

// Writes the value of a subgroup built-in of invocation `index` of the `count` that run together.
func subgroupBuiltIn(builtIn, index, count: u32, value: [*] u32)
{
    let id  = index % SubgroupSize
    let bit = 1_u32 << id
    let all = (1_u32 << SubgroupSize) - 1
    switch cast(SpvBuiltIn, builtIn)
    {
    case SpvBuiltIn.SubgroupSize:         value[0] = SubgroupSize
    case SpvBuiltIn.NumSubgroups:         value[0] = (count + SubgroupSize - 1) / SubgroupSize
    case SpvBuiltIn.SubgroupId:           value[0] = index / SubgroupSize
    case SpvBuiltIn.SubgroupInvocationId: value[0] = id
    case SpvBuiltIn.SubgroupEqMask:       value[0] = bit
    case SpvBuiltIn.SubgroupGeMask:       value[0] = all & ~(bit - 1)
    case SpvBuiltIn.SubgroupGtMask:       value[0] = all & ~(bit * 2 - 1)
    case SpvBuiltIn.SubgroupLeMask:       value[0] = bit * 2 - 1
    case SpvBuiltIn.SubgroupLtMask:       value[0] = bit - 1
    default: break
    }
}

// Returns the identity of an arithmetic subgroup operation, in the bits of the kind `kind`.
func groupIdentity(op: SpvOp, kind: ScalarKind)->u64
{
    let bits = scalarBits(kind)
    switch op
    {
    case SpvOp.GroupNonUniformIMul, SpvOp.GroupNonUniformLogicalAnd: return 1
    case SpvOp.GroupNonUniformUMin, SpvOp.GroupNonUniformBitwiseAnd: return Swag.U64.Max >> (64 - bits)
    case SpvOp.GroupNonUniformSMin:                                  return Swag.U64.Max >> (65 - bits)
    case SpvOp.GroupNonUniformSMax:                                  return cast #bit (u64, -1_s64) << (bits - 1)
    case SpvOp.GroupNonUniformFMul:                                  return floatBits(1, kind)
    case SpvOp.GroupNonUniformFMin:                                  return infinityBits(kind)
    case SpvOp.GroupNonUniformFMax:                                  return infinityBits(kind) | (1_u64 << (bits - 1))
    default: return 0
    }
}

// Combines two values of the kind `kind` for an arithmetic subgroup operation. A float result rounds
// to its own type, and a minimum or a maximum ignores a NaN.
func groupCombine(op: SpvOp, kind: ScalarKind, a, b: u64)->u64
{
    let sa = cast #bit (s64, a)
    let sb = cast #bit (s64, b)
    switch op
    {
    case SpvOp.GroupNonUniformIAdd:                                        return a + #wrap b
    case SpvOp.GroupNonUniformIMul:                                        return a * #wrap b
    case SpvOp.GroupNonUniformUMin:                                        return Math.min(a, b)
    case SpvOp.GroupNonUniformUMax:                                        return Math.max(a, b)
    case SpvOp.GroupNonUniformSMin:                                        return sb < sa ? b : a
    case SpvOp.GroupNonUniformSMax:                                        return sa < sb ? b : a
    case SpvOp.GroupNonUniformBitwiseAnd, SpvOp.GroupNonUniformLogicalAnd: return a & b
    case SpvOp.GroupNonUniformBitwiseOr, SpvOp.GroupNonUniformLogicalOr:   return a | b
    case SpvOp.GroupNonUniformBitwiseXor, SpvOp.GroupNonUniformLogicalXor: return a ^ b
    default: break
    }

    // The sum and the product of two 32-bit floats round to nearest in 64 bits first, which changes
    // nothing: 53 bits are more than twice 24 and two.
    let x = bitsFloat(a, kind)
    let y = bitsFloat(b, kind)
    switch op
    {
    case SpvOp.GroupNonUniformFAdd: return floatBits(x + y, kind)
    case SpvOp.GroupNonUniformFMul: return floatBits(x * y, kind)
    case SpvOp.GroupNonUniformFMin: return Math.isNaN(x) or y < x ? b : a
    case SpvOp.GroupNonUniformFMax: return Math.isNaN(x) or x < y ? b : a
    default: return a
    }
}

impl Machine
{
    // Compares how far two invocations that wait went: negative when `a` is behind `b`, zero when both
    // wait at the same dynamic instance of an instruction.
    mtd compareProgress(mod: *const Module, a, b: *const Lane)->s32
    {
        var depth = 0_u32
        while true
        {
            // A caller stands in its call, whose last word precedes the place it returns to.
            let p = depth < a.sp ? a.retPc[depth] - 1 : a.pc
            let q = depth < b.sp ? b.retPc[depth] - 1 : b.pc
            for ref loop in mod.loops
            {
                if p < loop.first or p >= loop.end or q < loop.first or q >= loop.end
                {
                    continue
                }

                let turnA = a.mem[loop.slot]
                let turnB = b.mem[loop.slot]
                if turnA != turnB
                {
                    return turnA < turnB ? -1 : 1
                }
            }

            if p != q
            {
                return p < q ? -1 : 1
            }

            if depth >= a.sp
            {
                return 0
            }

            depth += 1
        }

        return 0
    }

    // Returns the position of the lanes that wait the furthest behind, and parks the others that wait
    // at the same instruction in another iteration or call until [[Prism.SoftGpu.Spirv.Machine.unpark]].
    mtd selectTangle(mod: *const Module)->u32
    {
        var first: maybe *Lane
        for i in .laneCount where .lanes[i].blocked
        {
            let lane = ref .lanes[i]
            if first == null or .compareProgress(mod, lane, first) < 0
            {
                first = lane
            }
        }

        if first == null
        {
            return NoValue
        }

        for i in .laneCount
        {
            let lane = ref .lanes[i]
            if lane.blocked and lane.pc == first.pc and .compareProgress(mod, lane, first) != 0
            {
                lane.blocked = false
                lane.parked  = true
            }
        }

        return first.pc
    }

    // Lets the lanes that [[Prism.SoftGpu.Spirv.Machine.selectTangle]] parked wait again.
    mtd unpark()
    {
        for i in .laneCount
        {
            let lane = ref .lanes[i]
            lane.blocked = lane.blocked or lane.parked
            lane.parked  = false
        }
    }

    // Executes the subgroup operation at `pc` for the lanes that wait at it.
    //
    // They read each other's operand and no other lane: each has computed it in this invocation, so the
    // decoder does not declare it with [[Prism.SoftGpu.Spirv.Decoder.shareValue]].
    mtd execSubgroups(mod: *const Module, pc: u32)
        where ends .faults
    {
        var first = 0_u32
        while first < .laneCount
        {
            var reached = 0_u32
            for id in Math.min(SubgroupSize, .laneCount - first) where .lanes[first + id].waitsAt(pc)
            {
                reached |= 1_u32 << id
            }

            for id in SubgroupSize where (reached & (1_u32 << id)) != 0
            {
                .execSubgroup(mod, mod.code.storage() + pc, first, id, reached)
            }

            first += SubgroupSize
        }
    }

    // Returns the lanes among `reached` that take part in an operation: those that are not helpers,
    // or every one when all are.
    mtd participants(first, reached: u32)->u32
    {
        var result = 0_u32
        for id in SubgroupSize where (reached & (1_u32 << id)) != 0
        {
            if not .lanes[first + id].helper
            {
                result |= 1_u32 << id
            }
        }

        return result == 0 ? reached : result
    }

    // Executes the subgroup operation `rec` for invocation `id` of the subgroup whose first lane is
    // `first`. `reached` is the mask of the invocations that execute it.
    #[Swag.Safety(.All, false)]
    mtd execSubgroup(mod: *const Module, rec: [*] u32, first, id, reached: u32)
        where ends .faults
    {
        let lane   = ref .lanes[first + id]
        let mem    = lane.mem.storage()
        let op     = cast(SpvOp, rec[1])
        let d      = rec[2]
        let v      = rec[3]
        let words  = rec[4]
        let active = .participants(first, reached)
        var mask   = 0_u32     // Bits of a result of one word that hold no value.
        switch op
        {
        case SpvOp.GroupNonUniformElect:
            mem[d] = Swag.trailingZeros(active) == id ? 1 : 0

        case SpvOp.GroupNonUniformAll, SpvOp.GroupNonUniformAny, SpvOp.GroupNonUniformBallot:
            var votes = 0_u32
            for other in SubgroupSize where (active & (1_u32 << other)) != 0
            {
                let source = ref .lanes[first + other]
                votes |= (source.mem[v] != 0 ? 1_u32 : 0) << other
                if mod.checked and source.unset[v] != 0
                {
                    mask |= 1_u32 << other
                }
            }

            if op == SpvOp.GroupNonUniformBallot
            {
                mem[d] = votes
                Memory.clear(mem + d + 1, 12)
                if mod.checked
                {
                    fillUnset(lane.unset.storage() + d + 1, 3, 0)
                }
            }
            else
            {
                mem[d] = (op == SpvOp.GroupNonUniformAll ? votes == active : votes != 0) ? 1 : 0
                mask   = spread(mask)
            }

        case SpvOp.GroupNonUniformAllEqual:
            .execAllEqual(mod, rec, lane, first, active)
            return

        case SpvOp.GroupNonUniformInverseBallot, SpvOp.GroupNonUniformBallotBitExtract,
             SpvOp.GroupNonUniformBallotBitCount,
             SpvOp.GroupNonUniformBallotFindLSB, SpvOp.GroupNonUniformBallotFindMSB:
            .execBallot(mod, rec, lane, id)
            return

        case SpvOp.GroupNonUniformBroadcast,
             SpvOp.GroupNonUniformBroadcastFirst, SpvOp.GroupNonUniformShuffle,
             SpvOp.GroupNonUniformShuffleXor, SpvOp.GroupNonUniformShuffleUp,
             SpvOp.GroupNonUniformShuffleDown, SpvOp.GroupNonUniformRotateKHR,
             SpvOp.GroupNonUniformQuadBroadcast, SpvOp.GroupNonUniformQuadSwap:
            let other   = .sourceInvocation(mod, rec, lane, id, active)
            let present = other < SubgroupSize and (reached & (1_u32 << other)) != 0
            if present
            {
                Memory.copy(mem + d, .lanes[first + other].mem.storage() + v, words * 4)
            }
            else
            {
                Memory.clear(mem + d, words * 4)
            }

            // The value of an invocation that does not execute the operation is undefined, and a fault
            // only where it is used. One outside the subgroup has been reported already.
            if mod.checked
            {
                let unset = lane.unset.storage()
                if present and
                   not .lanes[first + other].killed and
                   (rec[7] == NoValue or unset[rec[7]] == 0)
                {
                    Memory.copy(unset + d, .lanes[first + other].unset.storage() + v, words * 4)
                }
                else
                {
                    let reported = op != SpvOp.GroupNonUniformRotateKHR and
                                   rec[7] != NoValue and
                                   unset[rec[7]] == 0 and
                                   mem[rec[7]] >= SubgroupSize
                    fillUnset(unset + d, words, reported ? 0 : NoValue)
                }
            }

            return

        default:
            .execReduction(mod, rec, first, id, reached)
            return
        }

        if mod.checked
        {
            lane.unset[d] = mask
        }
    }

    // Returns the invocation of the subgroup whose value a broadcast, a shuffle or a quad operation
    // reads for invocation `id`, or a number outside the subgroup.
    mtd sourceInvocation(mod: *const Module, rec: [*] u32, lane: *Lane, id, active: u32)->u32
        where ends .faults
    {
        let op = cast(SpvOp, rec[1])
        if op == SpvOp.GroupNonUniformBroadcastFirst
        {
            return Swag.trailingZeros(active)
        }

        let operand = lane.mem[rec[7]]
        if op == SpvOp.GroupNonUniformQuadSwap
        {
            // Horizontal, vertical, then diagonal.
            return id ^ (operand + 1)
        }

        // An invocation or a distance outside the subgroup is a mistake whoever uses the result.
        let rotate = op == SpvOp.GroupNonUniformRotateKHR
        if mod.checked and not rotate and operand >= SubgroupSize and lane.unset[rec[7]] == 0
        {
            if let fault = .report(mod, lane, .Index)
            {
                fault.detail = Format.toString("invocation or distance % in a subgroup of %", operand, SubgroupSize)
            }
        }

        switch op
        {
        case SpvOp.GroupNonUniformShuffleXor:
            return id ^ operand

        case SpvOp.GroupNonUniformShuffleUp:
            return operand > id ? NoValue : id - operand

        case SpvOp.GroupNonUniformShuffleDown:
            return operand >= SubgroupSize ? NoValue : id + operand

        case SpvOp.GroupNonUniformRotateKHR:
            let size = rec[8] == 0 ? SubgroupSize : rec[8]
            return (id & ~(size - 1)) | ((id + operand) & (size - 1))

        default:
            return operand
        }
    }

    // Executes `OpGroupNonUniformAllEqual` for a lane. A float compares by value: a NaN differs from
    // everything, and both zeros are equal.
    mtd execAllEqual(mod: *const Module, rec: [*] u32, lane: *Lane, first, active: u32)
    {
        let kind  = cast(ScalarKind, rec[5])
        let lead  = ref .lanes[first + Swag.trailingZeros(active)]
        var equal = true
        var mask  = 0_u32
        for other in SubgroupSize where (active & (1_u32 << other)) != 0
        {
            let source = ref .lanes[first + other]
            for i in rec[4] / scalarWords(kind)
            {
                let x = readScalar(lead.mem.storage(), rec[3], kind, i)
                let y = readScalar(source.mem.storage(), rec[3], kind, i)
                equal = equal and (isFloatKind(kind) ? bitsFloat(x, kind) == bitsFloat(y, kind) : x == y)
            }

            if mod.checked
            {
                mask |= anyUnset(source.unset.storage(), rec[3], rec[4])
            }
        }

        lane.mem[rec[2]] = equal ? 1 : 0
        if mod.checked
        {
            lane.unset[rec[2]] = spread(mask)
        }
    }

    // Executes an operation on a ballot, which each lane does alone.
    mtd execBallot(mod: *const Module, rec: [*] u32, lane: *Lane, id: u32)
        where ends .faults
    {
        let mem    = lane.mem.storage()
        let value  = mem + rec[3]
        let all    = (1_u32 << SubgroupSize) - 1
        let bits   = value[0] & all
        var result = 0_u32
        var mask   = mod.checked ? anyUnset(lane.unset.storage(), rec[3], 1) & all : 0
        switch cast(SpvOp, rec[1])
        {
        case SpvOp.GroupNonUniformInverseBallot:
            result = (bits >> id) & 1
            mask   &= 1_u32 << id

        case SpvOp.GroupNonUniformBallotBitExtract:
            let index = mem[rec[7]]
            result = index < 128 ? (value[index / 32] >> (index & 31)) & 1 : 0
            if mod.checked
            {
                mask = lane.unset[rec[7]] | (index < SubgroupSize ? mask & (1_u32 << index) : 0)
                if index >= SubgroupSize and mask == 0
                {
                    if let fault = .report(mod, lane, .Index)
                    {
                        fault.detail = Format.toString("bit % of a ballot of % invocations", index, SubgroupSize)
                    }
                }
            }

        case SpvOp.GroupNonUniformBallotBitCount:
            switch rec[6]
            {
            case GroupInclusive: result = Swag.countOnes(bits & ((2_u32 << id) - 1))
            case GroupExclusive: result = Swag.countOnes(bits & ((1_u32 << id) - 1))
            default: result = Swag.countOnes(bits)
            }

        case SpvOp.GroupNonUniformBallotFindLSB, SpvOp.GroupNonUniformBallotFindMSB:

            // An empty ballot has no such bit: the result is undefined.
            let lowest = rec[1] == cast(u32, SpvOp.GroupNonUniformBallotFindLSB)
            result = bits == 0 ? NoValue : (lowest ? Swag.trailingZeros(bits) : 31 - Swag.leadingZeros(bits))
            mask   |= bits == 0 ? NoValue : 0

        default:
            break
        }

        mem[rec[2]] = result
        if mod.checked
        {
            lane.unset[rec[2]] = spread(mask)
        }
    }

    // Executes an arithmetic operation for invocation `id`: over its subgroup or its cluster, or over the
    // invocations up to it. The values combine in the order of the invocations.
    mtd execReduction(mod: *const Module, rec: [*] u32, first, id, reached: u32)
    {
        let op    = cast(SpvOp, rec[1])
        let kind  = cast(ScalarKind, rec[5])
        let step  = scalarWords(kind)
        let size  = rec[8] == 0 ? SubgroupSize : rec[8]
        let group = ((1_u32 << size) - 1) << (id & ~(size - 1))
        var range = .participants(first, reached & group)
        switch rec[6]
        {
        case GroupInclusive: range &= (2_u32 << id) - 1
        case GroupExclusive: range &= (1_u32 << id) - 1
        default: break
        }

        let lane = ref .lanes[first + id]
        for i in rec[4] / step
        {
            var started = false
            var result  = groupIdentity(op, kind)
            var mask    = 0_u32
            for other in SubgroupSize where (range & (1_u32 << other)) != 0
            {
                let source = ref .lanes[first + other]
                let value  = readScalar(source.mem.storage(), rec[3], kind, i)
                result  = started ? groupCombine(op, kind, result, value) : value
                started = true
                if mod.checked
                {
                    mask |= anyUnset(source.unset.storage(), rec[3] + i * step, step)
                }
            }

            writeScalar(lane.mem.storage(), rec[2], kind, i, result)
            if mod.checked
            {
                fillUnset(lane.unset.storage() + rec[2] + i * step, step, spread(mask))
            }
        }
    }
}
