#global internal
#global namespace X64

using Core

// Names the shapes of the operations of a pack.
enum PackShape: u8
{
    Constant          // The bits `imm` in the low eight bytes, and `high` in the others
    Broadcast         // Value `sources[0]` in every lane
    BroadcastLoad     // What is at address `addresses[0]` in every lane
    Gather            // Each lane from a value, or from an address when `sources` has none
    Permute           // The lanes of `a` that `imm` tells, two bits for each
    Load              // Reads consecutive lanes at address `addresses[0]`
    LoadBytes         // The same, where each lane of 32 bits is a byte
    Unary             // `code` on `a`
    Negate            // `a` with the sign of the lanes that `imm` tells changed, one bit for each
    Shift             // `a` by `imm` bits, as the operation `op`
    Narrow            // The low byte of each lane of `a`, together
    Binary            // `code` on `a` and `b`
    MulAdd            // `code` on the product of `a` and `b`, and on `c`
    Store             // Writes `a` at address `addresses[0]`
}

const MaxLanes = 4_u32

// Holds one operation on a vector of 16 bytes, or on its low half. The operands are indices of operations.
struct PackOp
{
    shape:     PackShape
    type:      IrType     // Type of a lane
    count:     u32        // Number of lanes
    op:        IrOp
    code:      VectorCode
    commutes:  bool     // `a` and `b` can be exchanged
    isFolded:  bool     // A load that its only reader does itself
    a:         u32 = NoValue
    b:         u32 = NoValue
    c:         u32 = NoValue
    imm:       u64
    high:      u64
    values:    [MaxLanes] u32     // Value of the function that each lane holds, or `NoValue`
    sources:   [MaxLanes] u32
    addresses: [MaxLanes] u32
    readers:   u32     // Number of operands that are this operation
    last:      u32     // Last operation that reads it
    reg:       Reg
}

private enum LaneKind: u8
{
    Value        // `value`, which the instruction at `at` reads
    Memory       // Loaded from `address` by the instruction at `at`, in `value` if it is not folded
    Constant     // The bits `imm`
}

// Tells where one lane of an operand comes from.
private struct Lane
{
    kind:    LaneKind
    value:   u32 = NoValue
    address: u32 = NoValue
    at:      u32     // Position of the instruction that reads it
    imm:     u64
}

private struct LaneSet
{
    items: [MaxLanes] Lane
}

// Records that the pack does the work of the instruction at `at` on `size` bytes of memory.
private struct PackAccess
{
    address: u32
    size:    u32
    at:      u32
    isStore: bool
}

// Holds a store of the current block that a group can take.
private struct RecentStore
{
    index:       u32     // The instruction
    packedStart: s64     // Offset and size of the vector that wrote it, if any
    packedSize:  u32
    isTaken:     bool
}

private struct StoreGroup
{
    insts: [MaxLanes] u32
}

private const MaxPackOps      = 48_u64      // Operations of one pack
private const MaxPackAccesses = 96_u64      // Lanes that it reads and writes
private const MaxPackRegion   = 192_u32     // Instructions that it moves over
private const MaxByteRegion   = 384_u32     // A byte store can pack full-width work before it
private const MaxPackDepth    = 14_u32
private const MaxRecentStores = 24_u64

// Turns the same work on neighboring places in memory into work on vectors.
//
// ```text
// p.x += v.x * t
// p.y += v.y * t      one load of `v`, one of `p`, a product, a sum and a store
// p.z += v.z * t
// p.w += v.w * t
// ```
//
// It starts from the stores of a block that write consecutive places, and follows what they store as long
// as each lane comes from the same operation. All of it becomes one instruction, a pack, in place of the last
// store. The loads then happen later than they did, and the stores too: a pack is only made when no access
// in between can touch the same bytes.
//
// Four bytes, such as the ones of a pixel, are computed on lanes of 32 bits, as the scalar code does.
//
// Two lanes can also only differ by the sign of an operand, as in the product of two complex numbers.
//
// Two groups of stores that need the same vector make one pack. Each operation is done as the scalar code
// would, so that no result changes.
struct Packer
{
    private
    {
        target:       maybe *Body
        hasNewResult: bool            // Nothing else refers to what parameter 0 is the address of
        first:        u32             // First instruction of the block
        count:        u32             // Lanes of a group
        latest:       Array!{u32}     // Position in the block where each value was last written, or zero
        written:      Array!{u32}     // Values that have such a position
        stores:       Array!{RecentStore}
        groups:       Array!{StoreGroup}
        accesses:     Array!{PackAccess}
        firstOp:      u32
        gathersWords: bool
        shared:       u32             // Vectors of the first groups that the last one also needs
        known:        u32             // Operations of the first groups
        place:        u32             // Position of the pack
        taken:        Array!{u32}     // Reads of each value that the pack makes useless
        counted:      Array!{u32}
    }
}

impl Packer
{
    // Tells what the accesses that [[areDisjoint]] compares belong to.
    mtd setTarget(body: *Body, hasNewResult: bool)
        where .target keeps body
    {
        .target       = body
        .hasNewResult = hasNewResult
    }

    // Converts the blocks of the target, whose instructions were folded.
    mtd run()
        where ends .latest
        where ends .taken
    {
        let body = .body()
        .latest.clear()
        .latest.resize(body.values.count)
        .taken.clear()
        .taken.resize(body.values.count)
        .written.clear()
        for block in body.blocks where block.end - block.first >= 4
        {
            for count in [4_u32, 2]
            {
                .count = count
                .runBlock(block)
            }
        }
    }
}

// Groups of stores.
private impl Packer
{
    #[Swag.Inline]
    {
        mtd const body()->*Body            => unwrap .target
        mtd const instAt(at: u32)->*Inst   => ref .body().insts[at - 1]
        mtd const packOp(op: u32)->*PackOp => ref .body().packOps[op]
        mtd const isPending()->bool        => .groups.count != 0
        mtd const packCount()->u32         => cast(u32, .body().packOps.count)
    }

    mtd runBlock(block: Block)
    {
        .first = block.first
        .stores.clear()
        .reset()
        var hasStores = false
        for i in block.first until block.end
        {
            hasStores = hasStores or .body().insts[i].op == .Store
        }

        if not hasStores
        {
            return
        }

        for i in block.first until block.end
        {
            let inst = ref .body().insts[i]
            if .isBarrier(inst)
            {
                .flush()
                .stores.clear()
            }
            else if inst.op == .Store
            {
                .visitStore(inst, i)
            }

            let dst = .body().insts[i].dst
            if dst != NoValue
            {
                if not .latest[dst]
                {
                    .written.add(dst)
                }

                .latest[dst] = i + 1
            }
        }

        .flush()
        for value in .written
        {
            .latest[value] = 0
        }

        .written.clear()
    }

    // Tells whether no access can move across `inst`.
    internal mtd isBarrier(inst: *const Inst)->bool
    {
        switch inst.op
        {
        case .Nop:      return inst.flags & .Vector != .Zero
        case .Store:    return inst.form != .None
        case .MemEqual: return true
        case .DivS, .DivU, .RemS, .RemU: return inst.form == .CheckedDiv or inst.flags & (.NonZero | .ImmB) == .Zero
        default:        return traits(inst.op) & .Writes != .Zero
        }
    }

    mtd visitStore(inst: *const Inst, index: u32)
    {
        let size = 1_u32 << sizeLog2(inst.type)
        if (size < 4 and (size > 1 or .count != MaxLanes)) or size * .count > 16
        {
            // It can still make a later load wait.
            .remember(index)
            return
        }

        .remember(index)
        var group: StoreGroup
        if not .findGroup(inst, size, ref group)
        {
            return
        }

        // Share the vectors of the first groups when there are some, or start again.
        .place = index + 1
        if .isPending()
        {
            let ops      = .packCount()
            let accesses = .accesses.count
            .shared = 0
            .known  = ops
            if .addGroup(ref group) and .shared and .isLegal()
            {
                return
            }

            .body().packOps.resize(ops)
            .accesses.resize(accesses)
            .groups.resize(.groups.count - 1)
            .commit()

            // The first groups can have taken some of these stores.
            if not .findGroup(inst, size, ref group)
            {
                .reset()
                return
            }
        }

        .reset()
        .place = index + 1
        if not .addGroup(ref group) or not .isLegal()
        {
            .body().packOps.resize(.firstOp)
            .reset()
        }
    }

    mtd remember(index: u32)
    {
        if .stores.count == MaxRecentStores
        {
            .stores.removeAtOrdered(0)
        }

        .stores.add(RecentStore{index: index})
    }

    // Finds the stores that write a whole vector with the last one.
    mtd findGroup(inst: *const Inst, size: u32, group: *StoreGroup)->bool
    {
        // The last store is in the middle.
        var near: [2 * MaxLanes] u32
        let last = .body().addresses[inst.c]
        for ref store in .stores where not store.isTaken
        {
            let other = ref .body().insts[store.index]
            let place = ref .body().addresses[other.c]
            let delta = place.disp - #wrap last.disp
            let lane  = delta / cast(s64, size)
            if other.type == inst.type and
               hasSameBase(place, ref last) and
               delta % cast(s64, size) == 0 and
               lane > -cast(s64, .count) and
               lane < cast(s64, .count)
            {
                near[cast(u32, lane + cast(s64, MaxLanes))] = store.index + 1
            }
        }

        for back in .count
        {
            let start = MaxLanes + back + 1 - .count
            var found = true
            for k in .count
            {
                group.insts[k] = near[start + k] - #wrap 1
                found = found and near[start + k] != 0
            }

            if found
            {
                return true
            }
        }

        return false
    }

    mtd reset()
    {
        .groups.clear()
        .accesses.clear()
        .firstOp = .packCount()
        .shared  = 0
        .known   = .firstOp
    }

    mtd flush()
    {
        if .isPending()
        {
            .commit()
            .reset()
        }
    }

    // Adds what a group stores to the operations. The caller removes them when it fails.
    mtd addGroup(group: *const StoreGroup)->bool
    {
        .groups.add(deref group)
        let first = ref .body().insts[group.insts[0]]
        var lanes: LaneSet
        for k in .count
        {
            let index = group.insts[k]
            let inst  = ref .body().insts[index]
            if not .isAddressHeld(inst.c, index + 1)
            {
                return false
            }

            lanes.items[k] = (inst.flags & .ImmB) ? Lane{kind: .Constant, imm: inst.imm} : .laneOf(inst.b, index + 1)
            .accesses.add(PackAccess{inst.c, 1_u32 << sizeLog2(inst.type), index + 1, true})
        }

        let stored = first.type == .I8 ? .packBytes(ref lanes) : .pack(ref lanes, first.type, 0)
        if stored == NoValue
        {
            return false
        }

        var op = PackOp{shape: .Store, type: first.type, count: .count, a: stored}
        op.addresses[0] = first.c
        return .add(ref op) != NoValue
    }
}

// Tells whether two addresses only differ by their offset, when their values did not change in between.
func hasSameBase(a, b: *const Address)->bool
    where never writes
{
    return a.kind == b.kind and
           (a.kind == .Data or a.base == b.base) and
           a.index == b.index and
           (a.index == NoValue or a.scale == b.scale)
}

// Tells whether `op` is a sum or a difference of floats.
private func isSumOp(op: IrOp)->bool => op == .AddF or op == .SubF

// Vectors.
private impl Packer
{
    // Adds an operation, and returns its index or `NoValue` when there are too many.
    mtd add(op: *PackOp)->u32
    {
        if .packCount() - .firstOp >= MaxPackOps or .accesses.count > MaxPackAccesses
        {
            return NoValue
        }

        .body().packOps.add(deref op)
        return .packCount() - 1
    }

    // Tells whether `value` still holds in the pack what the instruction at `at` reads.
    mtd isHeld(value, at: u32)->bool => value == NoValue or .latest[value] < at

    mtd isAddressHeld(index, at: u32)->bool
    {
        let address = ref .body().addresses[index]
        return .isHeld(address.index, at) and (address.kind != .Value or .isHeld(address.base, at))
    }

    // Returns the only instruction that computes `value`, when it is one of this block.
    mtd localDef(value: u32)->maybe *Inst
    {
        return .body().values[value].lastDef > .first and .latest[value] ? .body().onlyDef(value) : null
    }

    mtd laneOf(value, at: u32)->Lane
    {
        var bits: u64
        if .body().constantOf(value, ref bits)
        {
            return Lane{kind: .Constant, value: value, at: at, imm: bits}
        }

        let def = .localDef(value)
        if def and def.op == .Load and def.type == .body().values[value].type
        {
            let position = .body().values[value].lastDef
            if .isAddressHeld(def.c, position)
            {
                return Lane{kind: .Memory, value: value, address: def.c, at: position}
            }
        }

        return Lane{kind: .Value, value: value, at: at}
    }

    // Returns the operation that computes `lanes`, or `NoValue` when there is none.
    mtd pack(lanes: *const LaneSet, type: IrType, depth: u32)->u32
    {
        var isConstant  = true
        var isMemory    = true
        var isSameValue = true
        for k in .count
        {
            let lane = ref lanes.items[k]
            isConstant  = isConstant and lane.kind == .Constant
            isMemory    = isMemory and lane.kind == .Memory
            isSameValue = isSameValue and lane.value != NoValue and lane.value == lanes.items[0].value
        }

        if isConstant
        {
            return .packConstant(lanes, type)
        }

        let found = .findVector(lanes, type)
        if found != NoValue
        {
            return found
        }

        if isMemory
        {
            let load = .packLoad(lanes, type)
            if load != NoValue
            {
                return load
            }
        }

        let permuted = isSameValue ? NoValue : .permute(lanes, type)
        if permuted != NoValue
        {
            return permuted
        }

        if isMemory
        {
            return .gather(lanes, type)
        }

        if isSameValue
        {
            if not .isHeld(lanes.items[0].value, lanes.items[0].at) or not .isAllHeld(lanes)
            {
                return NoValue
            }

            var op = PackOp{shape: .Broadcast, type: type, count: .count}
            setValues(ref op, lanes)
            op.sources[0] = lanes.items[0].value
            return .add(ref op)
        }

        if depth < MaxPackDepth
        {
            let ops      = .packCount()
            let accesses = .accesses.count
            let shared   = .shared
            let isSigned = isFloat(type) and .isAnyOpposite(lanes)
            let result   = isSigned ? .packOpposites(lanes, type, depth) : .packOperation(lanes, type, depth)
            if result != NoValue
            {
                return result
            }

            .body().packOps.resize(ops)
            .accesses.resize(accesses)
            .shared = shared
        }

        return .gather(lanes, type)
    }

    mtd isAllHeld(lanes: *const LaneSet)->bool
    {
        for k in .count
        {
            let lane = ref lanes.items[k]
            if lane.kind == .Value and not .isHeld(lane.value, lane.at)
            {
                return false
            }
        }

        return true
    }

    func setValues(op: *PackOp, lanes: *const LaneSet)
    {
        for k in MaxLanes
        {
            op.values[k] = k < op.count ? lanes.items[k].value : NoValue
        }
    }

    // Returns the vector that already holds `lanes`.
    mtd findVector(lanes: *const LaneSet, type: IrType)->u32
    {
        for i in .firstOp until .packCount()
        {
            let op     = .packOp(i)
            var isSame = op.type == type and op.count == .count and op.shape != .Store
            for k in .count where isSame
            {
                let lane = ref lanes.items[k]
                isSame = lane.value != NoValue and op.values[k] == lane.value
            }

            if isSame
            {
                if i < .known and op.shape >= .Load
                {
                    .shared += 1
                }

                // The other readers are the same instructions, which the accesses hold already.
                return i
            }
        }

        return NoValue
    }

    // Takes the lanes from a vector that has all of them at other places.
    mtd permute(lanes: *const LaneSet, type: IrType)->u32
    {
        if not isFloat(type)
        {
            return NoValue
        }

        for i in .firstOp until .packCount()
        {
            let source = .packOp(i)
            if source.type != type or
               source.count != .count or
               source.shape == .Store or
               source.shape == .Permute
            {
                continue
            }

            var op    = PackOp{shape: .Permute, type: type, count: .count, a: i}
            var found = 0_u32
            setValues(ref op, lanes)
            for k in .count where lanes.items[k].value != NoValue
            {
                for from in .count where source.values[from] == lanes.items[k].value
                {
                    op.imm |= from << (2 * k)
                    found  += 1
                    break
                }
            }

            if found == .count
            {
                return .add(ref op)
            }
        }

        return NoValue
    }

    // Returns the instruction that computes the opposite of a number in `lane`.
    mtd oppositeOf(lane: Lane)->maybe *Inst
    {
        let def = lane.kind == .Value ? .localDef(lane.value) : null
        return def and def.op == .NegF and def.form == .None and def.flags == .Zero ? def : null
    }

    mtd isAnyOpposite(lanes: *const LaneSet)->bool
    {
        for k in .count where .oppositeOf(lanes.items[k])
        {
            return true
        }

        return false
    }

    // Packs lanes, some of which are the opposite of a number.
    mtd packOpposites(lanes: *const LaneSet, type: IrType, depth: u32)->u32
    {
        var op    = PackOp{shape: .Negate, type: type, count: .count}
        var plain = deref lanes
        setValues(ref op, lanes)
        for k in .count
        {
            let def = .oppositeOf(lanes.items[k])
            if def
            {
                plain.items[k] = .laneOf(def.a, .body().values[lanes.items[k].value].lastDef)
                op.imm         |= 1_u64 << k
            }
            else
            {
                // The vector of the numbers already has this one.
                op.values[k] = NoValue
            }
        }

        op.a = .pack(ref plain, type, depth + 1)
        return op.a == NoValue ? NoValue : .add(ref op)
    }

    mtd packConstant(lanes: *const LaneSet, type: IrType)->u32
    {
        var op = PackOp{shape: .Constant, type: type, count: .count}
        setValues(ref op, lanes)
        let size = sizeLog2(type)
        for k in .count
        {
            let bits = zeroExtend(type, lanes.items[k].imm)
            let at   = k << size
            if at < 8
            {
                op.imm |= bits << (at * 8)
            }
            else
            {
                op.high |= bits << ((at - 8) * 8)
            }
        }

        if .count << size == 8
        {
            op.high = op.imm
        }

        return .add(ref op)
    }

    // Packs four bytes that are the low ones of integers of 32 bits.
    mtd packBytes(lanes: *const LaneSet)->u32
    {
        var wide: LaneSet
        for k in .count
        {
            let lane = ref lanes.items[k]
            let def  = lane.kind == .Value ? .localDef(lane.value) : null
            if not def or
               def.op != .Truncate or
               def.form != .None or
               def.flags != .Zero or
               .body().values[def.a].type != .I32
            {
                return NoValue
            }

            wide.items[k] = .laneOf(def.a, .body().values[lane.value].lastDef)
        }

        var op = PackOp{shape: .Narrow, type: .I8, count: .count}
        setValues(ref op, lanes)
        var unclamped = wide
        for k in .count
        {
            let lane  = ref wide.items[k]
            let value = lane.kind == .Value ? .clampedByte(lane.value) : NoValue
            if value == NoValue
            {
                unclamped = wide
                break
            }

            unclamped.items[k] = .laneOf(value, lane.at)
            if k + 1 == .count
            {
                op.imm = 1
            }
        }

        .gathersWords = op.imm != 0
        op.a = .pack(ref unclamped, .I32, 1)
        .gathersWords = false
        return op.a == NoValue ? NoValue : .add(ref op)
    }

    // Finds min(value, 255) chosen only when value is nonnegative.
    mtd clampedByte(value: u32)->u32
    {
        let lower = .localDef(value)
        if not lower or lower.op != .Select or lower.flags != .Fused or lower.form != .None
        {
            return NoValue
        }

        let upper = .localDef(lower.b)
        if not upper or upper.op != .Select or upper.flags != .Fused or upper.form != .None
        {
            return NoValue
        }

        let input = upper.b
        return .body().values[input].defs == 1 and
               .byteLimit(lower, input, 0, true) and .byteLimit(upper, input, 255, false) ? input : NoValue
    }

    mtd byteLimit(choice: *const Inst, input: u32, bound: u64, isLower: bool)->bool
    {
        var bits: u64
        if not .body().constantOf(choice.a, ref bits) or bits != bound
        {
            return false
        }

        let test = ref .body().insts[choice.c]
        if test.op != .LtS or test.type != .I32 or test.form != .None or
           (test.flags & ~(InstFlags.Fused | .ImmB | .Swapped)) != .Zero
        {
            return false
        }

        let first = isLower != ((test.flags & .Swapped) != .Zero)
        if first
        {
            if test.a != input
            {
                return false
            }

            return test.flags & .ImmB ? test.imm == bound : .body().constantOf(test.b, ref bits) and bits == bound
        }

        return not (test.flags & .ImmB) and test.b == input and .body().constantOf(test.a, ref bits) and bits == bound
    }

    // Packs lanes that are neighbor bytes in memory.
    mtd packByteLoad(lanes: *const LaneSet, defs: [MaxLanes] maybe *const Inst)->u32
    {
        var loads: LaneSet
        let source = unwrap defs[0]
        let start  = .laneOf(source.a, .body().values[lanes.items[0].value].lastDef)
        if start.kind != .Memory
        {
            return NoValue
        }

        let first = ref .body().addresses[start.address]
        for k in .count
        {
            let def = unwrap defs[k]
            if def.flags != .Zero or .body().values[def.a].type != .I8
            {
                return NoValue
            }

            let lane = .laneOf(def.a, .body().values[lanes.items[k].value].lastDef)
            if lane.kind != .Memory
            {
                return NoValue
            }

            loads.items[k] = lane
            let place = ref .body().addresses[lane.address]
            if not hasSameBase(place, first) or place.disp - #wrap first.disp != cast(s64, k)
            {
                return NoValue
            }
        }

        if .waitsForStore(ref loads, first, .count)
        {
            return NoValue
        }

        for k in .count
        {
            .accesses.add(PackAccess{loads.items[k].address, 1, loads.items[k].at, false})
        }

        var op = PackOp{shape: .LoadBytes, type: .I32, count: .count}
        setValues(ref op, lanes)
        op.addresses[0] = loads.items[0].address
        return .add(ref op)
    }

    // Packs a division by `divisor` of lanes that have 16 bits at most: a product and a shift.
    mtd packDivision(op: *PackOp, lanes: *const LaneSet, divisor: u64, depth: u32)->u32
    {
        var plan: DividePlan
        if op.type != .I32 or
           not .areAtMost(lanes, Swag.U16.Max) or
           not planShort(divisor, 16, ref plan) or
           plan.factor > Swag.U32.Max / Swag.U16.Max
        {
            return NoValue
        }

        let dividend = .pack(lanes, op.type, depth + 1)
        if dividend == NoValue
        {
            return NoValue
        }

        let twice   = plan.factor | plan.factor << 32
        var factor  = PackOp{shape: .Constant, type: .I32, count: .count, imm: twice, high: twice}
        var product = PackOp{shape: .Binary, type: .I32, count: .count, code: vectorCodeOf(.Mul, .I32), a: dividend}
        for k in MaxLanes
        {
            factor.values[k]  = NoValue
            product.values[k] = NoValue
        }

        product.b = .add(ref factor)
        op.a      = product.b == NoValue ? NoValue : .add(ref product)
        if op.a == NoValue
        {
            return NoValue
        }

        // The dividend is the operand of the scalar instruction, which [[isFaster]] counts.
        op.shape = .Shift
        op.op    = .ShrU
        op.b     = dividend
        op.imm   = plan.shift
        return .add(op)
    }

    // Tells whether each lane is known to be at most `limit`.
    mtd areAtMost(lanes: *const LaneSet, limit: u64)->bool
    {
        for k in .count
        {
            let lane = ref lanes.items[k]
            let most = lane.kind == .Constant ? lane.imm : lane.kind == .Value ? .mostOf(lane.value, 0) : Swag.U64.Max
            if most > limit
            {
                return false
            }
        }

        return true
    }

    // Returns a number that the integer `value` is never above.
    mtd mostOf(value, depth: u32)->u64
    {
        const MaxDepth = 6

        var bits: u64
        let body = .body()
        let type = body.values[value].type
        let all  = zeroExtend(type, Swag.U64.Max)
        if body.constantOf(value, ref bits)
        {
            return zeroExtend(type, bits)
        }

        let inst = body.onlyDef(value)
        if not inst or
           type > .I32 or
           inst.form != .None or
           (inst.flags & (.MemA | .MemB)) or
           depth == MaxDepth
        {
            return all
        }

        let isImm = inst.flags & .ImmB != .Zero
        let imm   = zeroExtend(type, inst.imm)
        switch inst.op
        {
        case .ExtendU, .Truncate, .Copy:
            return body.values[inst.a].type <= .I32 ? Math.min(.mostOf(inst.a, depth + 1), all) : all

        case .And:
            return isImm ? imm : all

        case .ShrU where isImm:
            return .mostOf(inst.a, depth + 1) >> cast(u32, imm)

        case .Sub where not isImm and body.constantOf(inst.a, ref bits):
            return .mostOf(inst.b, depth + 1) <= zeroExtend(type, bits) ? zeroExtend(type, bits) : all

        // Neither overflows 64 bits.
        case .Add, .Mul:
            let a      = .mostOf(inst.a, depth + 1)
            let b      = isImm ? imm : .mostOf(inst.b, depth + 1)
            let result = inst.op == .Add ? a + b : a * b
            return result <= all ? result : all

        case .Shl where isImm:
            let result = .mostOf(inst.a, depth + 1) << cast(u32, imm)
            return result <= all ? result : all

        default:
            return all
        }
    }

    // Packs lanes that all come from memory: from the same place, or from consecutive ones.
    mtd packLoad(lanes: *const LaneSet, type: IrType)->u32
    {
        let size       = 1_u32 << sizeLog2(type)
        let first      = ref .body().addresses[lanes.items[0].address]
        var isSame     = true
        var isSequence = true
        for k in .count
        {
            let place = ref .body().addresses[lanes.items[k].address]
            let delta = place.disp - #wrap first.disp
            if not hasSameBase(place, first)
            {
                return NoValue
            }

            isSame     = isSame and delta == 0
            isSequence = isSequence and delta == cast(s64, k * size)
        }

        if not isSame and (not isSequence or .waitsForStore(lanes, first, size * .count))
        {
            return NoValue
        }

        for k in .count
        {
            .accesses.add(PackAccess{lanes.items[k].address, size, lanes.items[k].at, false})
        }

        var op = PackOp{shape: isSame ? .BroadcastLoad : .Load, type: type, count: .count}
        setValues(ref op, lanes)
        op.addresses[0] = lanes.items[0].address
        return .add(ref op)
    }

    // Tells whether a vector would read bytes that smaller stores just wrote, which the processor
    // cannot give it before they reach the cache.
    mtd waitsForStore(lanes: *const LaneSet, first: *const Address, bytes: u32)->bool
    {
        for ref store in .stores
        {
            let inst = ref .body().insts[store.index]
            if store.index + 1 >= lanes.items[0].at
            {
                continue
            }

            // A store that became part of a pack left its place there.
            if store.packedSize
            {
                if store.packedStart < first.disp + cast(s64, bytes) and
                   first.disp < store.packedStart + cast(s64, store.packedSize) and
                   (store.packedStart != first.disp or store.packedSize < bytes)
                {
                    return true
                }

                continue
            }

            if inst.op != .Store
            {
                continue
            }

            let place = ref .body().addresses[inst.c]
            let size  = cast(s64, 1_u32 << sizeLog2(inst.type))
            if hasSameBase(place, first) and
               place.disp < first.disp + cast(s64, bytes) and
               first.disp < place.disp + size
            {
                return true
            }
        }

        return false
    }

    // Puts lanes that come from different places in one vector.
    mtd gather(lanes: *const LaneSet, type: IrType)->u32
    {
        if (not isFloat(type) and (type != .I32 or not .gathersWords)) or not .isAllHeld(lanes)
        {
            return NoValue
        }

        var op = PackOp{shape: .Gather, type: type, count: .count}
        setValues(ref op, lanes)
        for k in .count
        {
            let lane = ref lanes.items[k]
            op.sources[k]   = NoValue
            op.addresses[k] = NoValue
            if lane.kind == .Memory
            {
                op.addresses[k] = lane.address
                .accesses.add(PackAccess{lane.address, 1_u32 << sizeLog2(type), lane.at, false})
            }
            else if lane.value == NoValue
            {
                return NoValue
            }
            else
            {
                op.sources[k] = lane.value
            }
        }

        return .add(ref op)
    }

    // Packs lanes that the same operation computes.
    mtd packOperation(lanes: *const LaneSet, type: IrType, depth: u32)->u32
    {
        var defs: [MaxLanes] maybe *const Inst
        for k in .count
        {
            let lane = ref lanes.items[k]
            let def  = lane.kind == .Value ? .localDef(lane.value) : null
            if not def or def.type != type or def.dst != lane.value or (def.flags & .MemA)
            {
                return NoValue
            }

            defs[k] = def
            let kind = unwrap defs[0]
            if (def.op != kind.op and not (isSumOp(def.op) and isSumOp(kind.op))) or
               def.form != kind.form or
               (def.flags & .ImmB) != (kind.flags & .ImmB)
            {
                return NoValue
            }
        }

        let kind  = unwrap defs[0]
        var op    = PackOp{type: type, count: .count}
        var minus = 0_u64     // Lanes that subtract
        var first = 0_u32     // The one that tells the order of the operands
        setValues(ref op, lanes)
        for k in .count where (unwrap defs[k]).op == .SubF
        {
            first = minus ? first : k
            minus |= 1_u64 << k
        }

        let isMixed = minus != 0 and minus != (1_u64 << .count) - 1
        switch kind.op
        {
        case .AddF, .SubF, .MulF, .DivF, .Add, .Sub, .And, .Or, .Xor, .Mul:
            op.shape = kind.form == .None ? .Binary : .MulAdd
            op.code  = kind.form == .None ? vectorCodeOf(isMixed ? .AddF : kind.op, type) : VectorCode{.P66, .Op0F38, MulAddCode}

        case .ExtendU:
            return .packByteLoad(lanes, defs)

        case .Shl, .ShrU, .ShrS, .DivU:

            // By the same number everywhere.
            for k in .count
            {
                let def = unwrap defs[k]
                if type != .I32 or not (def.flags & .ImmB) or def.imm != kind.imm
                {
                    return NoValue
                }
            }

            op.shape = .Shift
            op.op    = kind.op
            op.imm   = kind.imm

        case .SqrtF:
            op.shape = .Unary
            op.code  = VectorCode{type == .F64 ? .P66 : .None, .Op0F, 0x51}

        case .FloorF, .CeilF, .TruncF:
            op.shape = .Unary
            op.code  = roundCodeOf(type)
            op.imm   = roundModeOf(kind.op)

        default:
            return NoValue
        }

        if op.code.opcode == 0 and op.shape != .Shift
        {
            return NoValue
        }

        // Exchange the operands of a lane that has them in the other order.
        op.commutes = not isMixed and (kind.form != .None or (traits(kind.op) & .Commutes) != .Zero)
        var a, b, c: LaneSet
        for k in .count
        {
            let def = unwrap defs[k]
            let at  = .body().values[lanes.items[k].value].lastDef
            a.items[k] = .laneOf(def.a, at)
            if op.shape == .Unary or op.shape == .Shift
            {
                continue
            }

            if def.flags & .ImmB
            {
                b.items[k] = Lane{kind: .Constant, at: at, imm: def.imm}
            }
            else if def.flags & .MemB
            {
                if not .isAddressHeld(def.c, at)
                {
                    return NoValue
                }

                b.items[k] = Lane{kind: .Memory, address: def.c, at: at}
            }
            else
            {
                b.items[k] = .laneOf(op.shape == .MulAdd ? def.c : def.b, at)
            }

            if op.shape == .MulAdd
            {
                c.items[k] = .laneOf(def.b, at)
            }
        }

        for k in .count where k != first and (op.commutes or (isMixed and (unwrap defs[k]).op == .AddF))
        {
            let straight = .likeness(ref a, first, ref a, k, type) + .likeness(ref b, first, ref b, k, type)
            let crossed  = .likeness(ref a, first, ref b, k, type) + .likeness(ref b, first, ref a, k, type)
            if crossed > straight
            {
                swap(ref a.items[k], ref b.items[k])
            }
        }

        if kind.op == .DivU
        {
            return .packDivision(ref op, ref a, zeroExtend(type, kind.imm), depth)
        }

        // The product of two integers of 15 bits is the sum of the products of their halves.
        if kind.op == .Mul and type == .I32 and .areAtMost(ref a, 0x7FFF) and .areAtMost(ref b, 0x7FFF)
        {
            op.code = VectorCode{.P66, .Op0F, 0xF5}
        }

        op.a = .pack(ref a, type, depth + 1)
        if op.a == NoValue
        {
            return NoValue
        }

        if op.shape != .Unary and op.shape != .Shift
        {
            op.b = .pack(ref b, type, depth + 1)
            if op.b == NoValue
            {
                return NoValue
            }
        }

        // One instruction subtracts the even lanes and adds the odd ones. For the others, subtracting is adding the opposite.
        if isMixed and minus == (0b0101 & ((1_u64 << .count) - 1))
        {
            op.code = VectorCode{type == .F64 ? .P66 : .PF2, .Op0F, 0xD0}
        }
        else if isMixed
        {
            var opposite = PackOp{shape: .Negate, type: type, count: .count, a: op.b, imm: minus}
            for k in MaxLanes
            {
                opposite.values[k] = NoValue
            }

            op.b = .add(ref opposite)
            if op.b == NoValue
            {
                return NoValue
            }
        }

        if op.shape == .MulAdd
        {
            op.c = .pack(ref c, type, depth + 1)
            if op.c == NoValue
            {
                return NoValue
            }
        }

        // Nothing is gained by working on lanes that all had to be brought together.
        for operand in [op.a, op.b, op.c] where operand != NoValue and .packOp(operand).shape != .Gather
        {
            return .add(ref op)
        }

        return NoValue
    }

    // Tells how well lane `second` of `others` goes with lane `first` of `lanes`.
    mtd likeness(lanes: *const LaneSet, first: u32, others: *const LaneSet, second: u32, type: IrType)->u32
    {
        let x = .withoutSign(lanes.items[first])
        let y = .withoutSign(others.items[second])
        if x.kind != y.kind
        {
            return 0
        }

        switch x.kind
        {
        case .Constant:
            return x.imm == y.imm ? 4 : 2

        case .Memory:
            let from  = ref .body().addresses[x.address]
            let next  = ref .body().addresses[y.address]
            let delta = next.disp - #wrap from.disp
            let apart = (cast(s64, second) - cast(s64, first)) << sizeLog2(type)
            return hasSameBase(from, next) and (delta == 0 or delta == apart) ? 4 : 1

        case .Value:
            if x.value == y.value
            {
                return 4
            }

            let one   = .localDef(x.value)
            let other = .localDef(y.value)
            return one and other and one.op == other.op and one.form == other.form ? 2 : 0
        }
    }

    // Returns what `lane` is the opposite of, or `lane`.
    mtd withoutSign(lane: Lane)->Lane
    {
        let def = .oppositeOf(lane)
        return def ? .laneOf(def.a, .body().values[lane.value].lastDef) : lane
    }
}

// Legality.
private impl Packer
{
    // Tells whether the accesses of the pack can all happen at its place.
    mtd isLegal()->bool
    {
        var from = .place
        for ref access in .accesses
        {
            from = Math.min(from, access.at)
        }

        let first = .instAt(.groups[0].insts[0] + 1)
        let limit = first.type == .I8 ? MaxByteRegion : MaxPackRegion
        if .place - from > limit or not .areStoresApart()
        {
            return false
        }

        for at in from until .place
        {
            let inst = .instAt(at)
            if inst.op == .Nop and not (inst.flags & .Vector)
            {
                continue
            }

            if inst.op == .Nop and inst.form == .Pack
            {
                if not .isPackApart(inst, at)
                {
                    return false
                }

                continue
            }

            if .isBarrier(inst)
            {
                return false
            }

            let isFused  = inst.flags & .Fused != .Zero
            let isSelect = inst.op == .Select
            if isFused and not isSelect
            {
                // The instruction that uses it does the work.
                continue
            }

            let source = isFused ? ref .body().insts[inst.c] : inst
            let isRead = source.op == .Load or (source.flags & (.MemA | .MemB)) != .Zero
            if isRead and not .isApart(source.c, 1_u32 << sizeLog2(source.type), at, false)
            {
                return false
            }

            if inst.op == .Store and
               not .isOwnStore(at) and
               not .isApart(inst.c, 1_u32 << sizeLog2(inst.type), at, true)
            {
                return false
            }
        }

        return true
    }

    // Tells whether what pack `inst`, which is done, reads and writes can stay before the accesses of this one that came
    // first.
    mtd isPackApart(inst: *const Inst, at: u32)->bool
    {
        let done = .body().vectorLoops[inst.a]
        for i in done.first until done.end
        {
            let op    = .packOp(i)
            let isAll = op.shape == .Load or op.shape == .LoadBytes or op.shape == .Store
            if not isAll and op.shape != .BroadcastLoad and op.shape != .Gather
            {
                continue
            }

            let size = op.shape == .LoadBytes ? 1_u32 : 1_u32 << sizeLog2(op.type)
            for k in op.shape == .Gather ? op.count : 1
            {
                let address = op.addresses[k]
                if address != NoValue and not .isApart(address, isAll ? size * op.count : size, at, op.shape == .Store)
                {
                    return false
                }
            }
        }

        return true
    }

    mtd isOwnStore(at: u32)->bool
    {
        for ref group in .groups
        {
            for k in .count where group.insts[k] + 1 == at
            {
                return true
            }
        }

        return false
    }

    // Tells whether an access at `at` can stay before those of the pack that came first: all of them
    // for a store, or only the stores for a load.
    mtd isApart(address, size, at: u32, isStore: bool)->bool
    {
        for ref access in .accesses where access.at < at and (isStore or access.isStore)
        {
            if not .areDisjoint(address, size, access.address, access.size)
            {
                return false
            }
        }

        return true
    }

    // Tells whether the stores of two groups can be done one group after the other, whatever the order of their lanes was.
    mtd areStoresApart()->bool
    {
        for ref access, i in .accesses where access.isStore
        {
            for k in i where .accesses[k].isStore
            {
                let other = .accesses[k]
                if other.at > access.at and not .areDisjoint(access.address, access.size, other.address, other.size)
                {
                    return false
                }
            }
        }

        return true
    }

    // Tells whether two accesses are known not to share a byte.
    internal mtd areDisjoint(first, firstSize, second, secondSize: u32)->bool
    {
        let a = ref .body().addresses[first]
        let b = ref .body().addresses[second]
        if hasSameBase(a, b)
        {
            return a.disp + #wrap cast(s64, firstSize) <= b.disp or b.disp + #wrap cast(s64, secondSize) <= a.disp
        }

        let one   = .objectOf(a)
        let other = .objectOf(b)
        if one.kind == .Value or other.kind == .Value
        {
            return .isOutside(one, other) or .isOutside(other, one)
        }

        return one.kind != other.kind or
               (one.kind == .Slot and one.base != other.base) or
               (one.object and other.object and one.object != other.object)
    }

    // Returns the start of the object that `address` is in, without the index: a stack slot, a variable of the module
    // data, or a value when nothing more is known.
    mtd objectOf(address: *const Address)->Address
    {
        const MaxSteps = 4

        var value = address.base
        for _ in address.kind == .Value ? MaxSteps : 0
        {
            // What is added to the address of an object stays in this object.
            let def = .body().onlyDef(value)
            if not def
            {
                break
            }

            if def.op == .SlotAddress and def.c != NoValue
            {
                let place = ref .body().addresses[def.c]
                if place.kind != .Value
                {
                    return Address{kind: place.kind, base: place.base, object: place.object}
                }

                value = place.base
            }
            else if def.op == .Add and not (def.flags & .MemA)
            {
                value = def.a
            }
            else
            {
                break
            }
        }

        return Address{kind: address.kind, base: address.base, index: address.index, object: address.object}
    }

    // Tells whether the address `pointer`, a parameter, cannot be in `object`: a stack slot of this
    // function, or the new result that another parameter is the address of.
    mtd isOutside(pointer, object: Address)->bool
    {
        if not .isParameter(pointer)
        {
            return false
        }

        return object.kind == .Slot or
               (.hasNewResult and object.base == 0 and pointer.base != 0 and .isParameter(object))
    }

    mtd isParameter(address: Address)->bool
    {
        if address.kind != .Value or address.index != NoValue
        {
            return false
        }

        let info = ref .body().values[address.base]
        return info.isParam and info.defs == 1
    }
}

// Conversion.
private impl Packer
{
    // Writes the pack in place of its last store, if it is faster than the scalar code.
    mtd commit()
    {
        var clobbers: u32
        .foldLoads()
        if not .isFaster() or not .assign(ref clobbers)
        {
            .body().packOps.resize(.firstOp)
            return
        }

        // The place is the one of the last store of the last group that was accepted.
        var place = 0_u32
        for ref group in .groups
        {
            for k in .count
            {
                place = Math.max(place, group.insts[k])
            }
        }

        let body     = .body()
        let first    = body.arguments.count
        let position = body.insts[place].position
        for i in .firstOp until .packCount()
        {
            let op = .packOp(i)
            switch op.shape
            {
            case .Broadcast:
                .addArgument(op.sources[0])

            case .Gather:
                for k in op.count
                {
                    .addArgument(op.sources[k])
                    .addAddress(op.addresses[k])
                }

            case .BroadcastLoad, .Load, .LoadBytes, .Store:
                .addAddress(op.addresses[0])

            default:
                break
            }
        }

        .markStores()
        for ref group in .groups
        {
            for k in .count
            {
                body.remove(ref body.insts[group.insts[k]])
            }
        }

        body.insts[place] = Inst{
            op: .Nop,
            type: .Void,
            flags: .Vector,
            form: .Pack,
            dst: NoValue,
            a: cast(u32, body.vectorLoops.count),
            b: cast(u32, first),
            position: position,
            imm: body.arguments.count - first}
        body.vectorLoops.add(VectorLoop{.firstOp, .packCount(), 1, clobbers})
    }

    mtd addArgument(value: u32)
    {
        if value != NoValue
        {
            .body().arguments.add(value)
            .body().values[value].uses += 1
        }
    }

    mtd addAddress(index: u32)
    {
        if index != NoValue
        {
            let address = .body().addresses[index]
            .addArgument(address.index)
            .addArgument(address.kind == .Value ? address.base : NoValue)
        }
    }

    // Keeps the place of the vectors that the stores became.
    mtd markStores()
    {
        for ref store in .stores
        {
            for ref group in .groups
            {
                for k in .count where group.insts[k] == store.index
                {
                    let inst = ref .body().insts[group.insts[0]]
                    store.isTaken     = true
                    store.packedStart = .body().addresses[inst.c].disp
                    store.packedSize  = .count << sizeLog2(inst.type)
                }
            }
        }
    }

    // Counts one read of `value` less.
    mtd take(value: u32)
    {
        if value != NoValue
        {
            if not .taken[value]
            {
                .counted.add(value)
            }

            .taken[value] += 1
        }
    }

    // Compares the scalar instructions that disappear with those of the pack, in halves of an instruction.
    //
    // The gain must be clear: a vector that is loaded just after smaller stores wrote it waits for them, and
    // only those of the same block are known here.
    mtd isFaster()->bool
    {
        const MinGain   = 6_u32     // With at least one computation
        const MinMoved  = 8_u32     // When the pack only copies
        const IsRemoved = 0x8000_0000_u32

        var gain, cost: u32
        var computes:   bool
        for ref group in .groups
        {
            for k in .count
            {
                let inst = ref .body().insts[group.insts[k]]
                gain += 2
                .take((inst.flags & .ImmB) ? NoValue : inst.b)
            }
        }

        // An operation comes after its operands.
        var i = .packCount()
        while i > .firstOp
        {
            i -= 1
            let op = .packOp(i)
            switch op.shape
            {
            case .Constant:      cost += op.imm | op.high ? op.imm == op.high ? 1 : 3 : 1
            case .BroadcastLoad: cost += 1
            case .Load:          cost += op.isFolded ? 1 : 2
            case .Gather:        cost += op.count * 2 - 1
            case .Narrow:        cost += op.imm ? 4 : 2
            default:             cost += 2
            }

            if op.shape == .Store or op.shape == .Permute
            {
                // The vector that a permutation reads has the same values.
                continue
            }

            let isOperation = op.shape >= .Unary
            computes = computes or isOperation
            for k in op.count
            {
                let value = op.values[k]
                if value == NoValue or .taken[value] != .body().values[value].uses
                {
                    continue
                }

                let def = .localDef(value)
                if not def
                {
                    continue
                }

                .taken[value] = IsRemoved
                gain += 2
                if op.shape == .Narrow and op.imm
                {
                    let lower = .localDef(def.a)
                    if not lower or .body().values[def.a].uses != 1
                    {
                        continue
                    }

                    // Each removed select also removes its comparison. Each
                    // comparison reads the original word, as does the upper
                    // select. The ordinary operand accounting takes one read.
                    gain += 4
                    if .body().values[lower.b].uses == 1
                    {
                        let source = .packOp(op.a).values[k]
                        gain += 4
                        .take(source)
                        .take(source)
                    }
                }

                if not isOperation
                {
                    continue
                }

                for operand in [op.a, op.b, op.c] where operand != NoValue
                {
                    let read   = .packOp(operand)
                    let isSame = read.shape == .Negate and read.values[k] == NoValue
                    let source = isSame ? .packOp(read.a) : read
                    .take(source.values[k])
                    let isLoad = source.shape == .Load or
                                 source.shape == .BroadcastLoad or
                                 source.shape == .Gather
                    gain += isLoad and source.values[k] == NoValue ? 1 : 0
                }
            }
        }

        for value in .counted
        {
            .taken[value] = 0
        }

        .counted.clear()
        return gain >= cost + (computes ? MinGain : MinMoved)
    }

    // Lets an operation read one of its operands in memory.
    mtd foldLoads()
    {
        for i in .firstOp until .packCount()
        {
            let op = .packOp(i)
            for operand in [op.a, op.b, op.c] where operand != NoValue
            {
                .packOp(operand).readers += 1
            }
        }

        for i in .firstOp until .packCount()
        {
            let op = .packOp(i)
            if op.shape != .Binary and op.shape != .MulAdd
            {
                continue
            }

            if op.commutes and .isFoldable(op.a) and not .isFoldable(op.b)
            {
                swap(ref op.a, ref op.b)
            }

            if .isFoldable(op.b)
            {
                .packOp(op.b).isFolded = true
            }
            else if op.shape == .MulAdd and .isFoldable(op.c)
            {
                .packOp(op.c).isFolded = true
            }
        }
    }

    mtd isFoldable(index: u32)->bool
    {
        let op = .packOp(index)
        return op.shape == .Load and op.readers == 1 and op.count << sizeLog2(op.type) == 16
    }

    // Gives a register to each operation. Returns false when there are not enough.
    mtd assign(clobbers: *u32)->bool
    {
        for i in .firstOp until .packCount()
        {
            let op = .packOp(i)
            for operand in [op.a, op.b, op.c] where operand != NoValue
            {
                // The stores come after all the rest.
                .packOp(operand).last = op.shape == .Store ? .packCount() : Math.max(i, .packOp(operand).last)
            }
        }

        var free = 0xFFFF_u32
        for i in .firstOp until .packCount()
        {
            let op = .packOp(i)
            if op.shape == .Store or op.isFolded
            {
                continue
            }

            var best = NoReg
            for operand in [op.c, op.a, op.b] where operand != NoValue
            {
                let source = .packOp(operand)
                if source.isFolded or source.last != i
                {
                    continue
                }

                // A fused operation writes one of its operands.
                free |= 1_u32 << cast(u32, source.reg - FirstXmm)
                best = best == NoReg ? source.reg : best
            }

            if not free
            {
                return false
            }

            // The last registers are the ones that the code around uses least.
            op.reg         = best != NoReg ? best : FirstXmm + cast(u8, 31 - Math.leadingZeros(free))
            free           &= ~(1_u32 << cast(u32, op.reg - FirstXmm))
            deref clobbers |= 1_u32 << cast(u32, op.reg)
        }

        return true
    }
}

// Machine code.
impl Emitter
{
    // Writes the pack `inst`: the operations, then the stores.
    mtd emitPack(inst: *const Inst)
        where ends .asm.fixups
        where ends .pool
        where ends .requests
    {
        let pack = .body.vectorLoops[inst.a]
        .asm.need(cast(u64, pack.end - pack.first + 1) * 8 * MaxInstruction)
        for i in pack.first until pack.end where not .body.packOps[i].isFolded
        {
            .emitPackOp(ref .body.packOps[i])
        }

        for i in pack.first until pack.end where .body.packOps[i].shape == .Store
        {
            let op     = ref .body.packOps[i]
            let source = .body.packOps[op.a].reg
            let into   = memOperand(.addressOf(op.addresses[0]))
            if op.type == .I8
            {
                .asm.vex(false, .P66, .Op0F, 0x7E, source, NoReg, into)
            }
            else if op.count << sizeLog2(op.type) == 16
            {
                .asm.vex(false, .None, .Op0F, 0x11, source, NoReg, into)
            }
            else
            {
                .asm.vex(false, .P66, .Op0F, 0xD6, source, NoReg, into)
            }
        }
    }

    private mtd emitPackOp(op: *const PackOp)
    {
        let asm = ref .asm
        let ops = .body.packOps.storage()
        let dst = op.reg
        switch op.shape
        {
        case .Constant:
            if op.imm | op.high == 0
            {
                asm.vex(false, .None, .Op0F, 0x57, dst, dst, regOperand(dst))
            }
            else if op.imm == op.high
            {
                asm.vex(false, .PF2, .Op0F, 0x12, dst, NoReg, memOperand(.poolMem(op.imm)))
            }
            else
            {
                asm.vex(false, .PF3, .Op0F, 0x7E, dst, NoReg, memOperand(.poolMem(op.imm)))
                asm.vex(false, .None, .Op0F, 0x16, dst, dst, memOperand(.poolMem(op.high)))
            }

        case .Broadcast:
            var from = .source(op.sources[0], R10)
            if from.reg != NoReg and not isXmm(from.reg)
            {
                asm.vex(false, .P66, .Op0F, 0x6E, dst, NoReg, from, w: sizeLog2(op.type) == 3)
                from = regOperand(dst)
            }

            .emitPackBroadcast(dst, from, op.type)

        case .BroadcastLoad:
            .emitPackBroadcast(dst, memOperand(.addressOf(op.addresses[0])), op.type)

        case .Load:
            let from = memOperand(.addressOf(op.addresses[0]))
            if op.count << sizeLog2(op.type) == 16
            {
                asm.vex(false, .None, .Op0F, 0x10, dst, NoReg, from)
            }
            else
            {
                asm.vex(false, .PF3, .Op0F, 0x7E, dst, NoReg, from)
            }

        case .LoadBytes:
            asm.vex(false, .P66, .Op0F38, 0x31, dst, NoReg, memOperand(.addressOf(op.addresses[0])))

        case .Shift:
            let digit = op.op == .Shl ? 6_u8 : op.op == .ShrU ? 2_u8 : 4_u8
            asm.vex(false, .P66, .Op0F, 0x72, digit, dst, regOperand(ops[op.a].reg), trail: 1)
            asm.byte(cast(u8, op.imm))

        case .Narrow:
            if op.imm
            {
                let from = ops[op.a].reg
                asm.vex(false, .P66, .Op0F, 0x6B, dst, from, regOperand(from))
                asm.vex(false, .P66, .Op0F, 0x67, dst, dst, regOperand(dst))
            }
            else
            {
                const LowBytes = 0x8080_8080_0C08_0400_u64
                asm.vex(false, .P66, .Op0F38, 0x00, dst, ops[op.a].reg, memOperand(.poolVector([LowBytes, LowBytes, LowBytes, LowBytes])))
            }

        case .Gather:
            .emitPackGather(op)

        case .Unary:
            asm.vex(false, op.code.prefix, op.code.map, cast(u8, op.code.opcode), dst, NoReg, regOperand(ops[op.a].reg))
            if op.code.map == .Op0F3A
            {
                asm.byte(cast(u8, op.imm))
            }

        case .Permute:
            let isWide = op.type == .F64
            let picked = isWide ? (op.imm & 1) | (op.imm >> 1 & 2) : op.imm
            asm.vex(false, .P66, .Op0F3A, isWide ? 0x05 : 0x04, dst, NoReg, regOperand(ops[op.a].reg), trail: 1)
            asm.byte(cast(u8, picked))

        case .Negate:
            var signs: [4] u64
            for k in op.count where op.imm >> k & 1
            {
                let bit = (k + 1) << (sizeLog2(op.type) + 3)
                signs[(bit - 1) / 64] |= 1_u64 << ((bit - 1) & 63)
            }

            asm.vex(false, .None, .Op0F, 0x57, dst, ops[op.a].reg, memOperand(.poolVector(signs)))

        case .Binary:
            asm.vex(false, op.code.prefix, op.code.map, cast(u8, op.code.opcode), dst, ops[op.a].reg, .packOperand(op.b))

        case .MulAdd:
            .emitPackMulAdd(op)

        case .Store:
            break
        }
    }

    // Returns where an operation finds operand `index`.
    private mtd packOperand(index: u32)->Operand
    {
        let op = ref .body.packOps[index]
        return op.isFolded ? memOperand(.addressOf(op.addresses[0])) : regOperand(op.reg)
    }

    private mtd emitPackBroadcast(dst: Reg, from: Operand, type: IrType)
    {
        if sizeLog2(type) == 3
        {
            .asm.vex(false, .PF2, .Op0F, 0x12, dst, NoReg, from)
        }
        else
        {
            .asm.vex(false, .P66, .Op0F38, 0x18, dst, NoReg, from)
        }
    }

    private mtd emitPackGather(op: *const PackOp)
    {
        let asm    = ref .asm
        let isWide = op.type == .F64
        if op.type == .I32 and op.count == 4 and .gatherSpills(op)
        {
            return
        }

        var low    = op.reg
        for k in op.count
        {
            let from = op.sources[k] != NoValue ? .source(op.sources[k], R10) : memOperand(.addressOf(op.addresses[k]))
            if op.type == .I32
            {
                if k == 0
                {
                    asm.vex(false, .P66, .Op0F, 0x6E, op.reg, NoReg, from)
                }
                else
                {
                    asm.vex(false, .P66, .Op0F3A, 0x22, op.reg, op.reg, from, trail: 1)
                    asm.byte(cast(u8, k))
                }

                continue
            }

            if k == 0
            {
                if from.reg != NoReg
                {
                    low = from.reg
                }
                else
                {
                    asm.vex(false, isWide ? .PF2 : .PF3, .Op0F, 0x10, op.reg, NoReg, from)
                }

                continue
            }

            if isWide
            {
                asm.vex(false, .P66, .Op0F, from.reg != NoReg ? 0x14 : 0x16, op.reg, low, from)
            }
            else
            {
                asm.vex(false, .P66, .Op0F3A, 0x21, op.reg, low, from, trail: 1)
                asm.byte(cast(u8, k << 4))
            }

            low = op.reg
        }
    }

    // Each spill occupies eight bytes. Four consecutive spills can be read
    // in two halves, keeping only the low word of each slot.
    private mtd gatherSpills(op: *const PackOp)->bool
    {
        let source = op.sources[0]
        if source == NoValue
        {
            return false
        }

        let place = .allocator.places[source]
        if place < SpillBase or place >= LoadedBase - 3
        {
            return false
        }

        for k in 4_u32
        {
            let value = op.sources[k]
            if value == NoValue or .body.values[value].remat or .allocator.places[value] != place + k
            {
                return false
            }
        }

        .asm.vex(false, .None, .Op0F, 0x10, op.reg, NoReg, memOperand(.homeOf(place)))
        .asm.vex(false, .None, .Op0F, 0xC6, op.reg, op.reg, memOperand(.homeOf(place + 2)), trail: 1)
        .asm.byte(0x88)
        return true
    }

    // Computes `a * b + c`, one of which can be in memory.
    private mtd emitPackMulAdd(op: *const PackOp)
    {
        const Copy  = 0x28_u8
        const Form1 = 0x10_u8     // From `dst = a * dst + b` to `dst = a * b + dst`, and the opposite to `dst = dst * b + a`

        let asm    = ref .asm
        let ops    = .body.packOps.storage()
        let opcode = cast(u8, op.code.opcode)
        let isWide = op.type == .F64
        let dst    = op.reg
        var a      = ops[op.a].reg
        var b      = ops[op.b].reg
        let c      = ops[op.c].reg
        if ops[op.c].isFolded
        {
            if dst == b
            {
                swap(ref a, ref b)
            }

            if dst != a
            {
                asm.vex(false, .None, .Op0F, Copy, dst, NoReg, regOperand(a))
            }

            asm.vex(false, .P66, .Op0F38, opcode, dst, b, .packOperand(op.c), w: isWide)
            return
        }

        let isLoad = ops[op.b].isFolded
        if dst == a or (dst == b and not isLoad)
        {
            if isLoad
            {
                asm.vex(false, .P66, .Op0F38, opcode - Form1, dst, c, .packOperand(op.b), w: isWide)
            }
            else
            {
                asm.vex(false, .P66, .Op0F38, opcode, dst, dst == a ? b : a, regOperand(c), w: isWide)
            }

            return
        }

        if dst != c
        {
            asm.vex(false, .None, .Op0F, Copy, dst, NoReg, regOperand(c))
        }

        asm.vex(false, .P66, .Op0F38, opcode + Form1, dst, a, .packOperand(op.b), w: isWide)
    }
}
