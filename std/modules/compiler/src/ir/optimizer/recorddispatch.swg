#global internal

using Core

// A small immutable instruction table can dispatch on its record index.
// Each arm then knows the operand fields, and the original dispatch
// still handles indexes that have no record in the table.
//
// In `release-safe`, tests stand between the start of the turn and the dispatch: the index is in the table, a
// counter does not overflow. Each arm repeats them, and those that its constant index decides fold later.
struct RecordDispatch
{
    private
    {
        reads: Array!{u32}
        arms:  [256] u32
    }
}

private const MaxChecks = 4_u32     // Tests from the start of a turn to the dispatch

private struct DispatchTable
{
    address, selector, index, stride, count: u32
    base: u64

    // Blocks of a turn up to the one that dispatches, each one going to the next when its test passes.
    blocks: [MaxChecks + 1] u32
    length: u32
}

impl RecordDispatch
{
    mtd run(f: *IrFunction, graph: *FlowGraph, module: *const IrModule, places: [..] const KeptPlace)->bool
    {
        if places.count == 0 or f.code.count > 1200 or f.blocks.count < 12
        {
            return false
        }

        let defs = graph.describeValues(f)
        for head in graph.order where head and graph.predecessorsOf(head).count >= 2
        {
            var table = DispatchTable{}
            table.blocks[0] = head
            table.length    = 1
            for
            {
                let at     = table.blocks[table.length - 1]
                let branch = f.terminatorOf(at)
                if branch.op != .Branch
                {
                    break
                }

                let eq = defs.instructionOf(f, branch.dst)
                if eq and eq.op == .Eq and eq.type == .I8 and f.blocks[at].count >= (at == head ? 3 : 2) and
                   defs.at[branch.dst] == f.blocks[at].first + f.blocks[at].count - 2
                {
                    let selector = defs.numberOf(f, eq.b, NoValue) <= 255 ? eq.a : eq.b
                    if describeDispatch(f, defs, module, places, ref table, selector) and .findArms(f, graph, defs, at, table.selector)
                    {
                        .rewrite(f, graph, ref table, module.data.toSlice())
                        return true
                    }
                }

                // The dispatch can come after a test that leads to a stop.
                let stopsFirst = isStop(f, branch.a)
                if table.length > MaxChecks or stopsFirst == isStop(f, branch.b)
                {
                    break
                }

                let next = stopsFirst ? branch.b : branch.a
                if next == head or graph.predecessorsOf(next).count != 1
                {
                    break
                }

                table.blocks[table.length] = next
                table.length += 1
            }
        }

        return false
    }
}

private func isOneOf(blocks: [..] const u32, block: u32)->bool
{
    for part in blocks
    {
        if part == block
        {
            return true
        }
    }

    return false
}

// Tells which table `selector` is read from, and writes it in `into`.
private func describeDispatch(f: *IrFunction, defs: *const Definitions, module: *const IrModule, places: [..] const KeptPlace,
                              into: *DispatchTable, selector: u32)->bool
{
    let chain = into.blocks[0 until into.length]
    let load  = defs.instructionOf(f, selector)
    if not load or load.op != .Load or load.imm != 0 or not isOneOf(chain, defs.block[selector])
    {
        return false
    }

    let address = defs.instructionOf(f, load.a)
    if not address or address.op != .Add
    {
        return false
    }

    var base  = defs.instructionOf(f, address.a)
    var scale = defs.instructionOf(f, address.b)
    if base and base.op == .Shl
    {
        swap(ref base, ref scale)
    }

    if not base or base.op != .GlobalAddress or base.detail != 1 or base.a == WholeData or not scale or
       scale.op != .Shl or scale.type != .I64
    {
        return false
    }

    let shift = defs.numberOf(f, scale.b, NoValue)
    let place = KeptCode.findPlace(places, base.imm)
    if shift < 1 or shift > 5 or place == NoValue or places[place].offset != base.imm
    {
        return false
    }

    let size   = places[place].size - 1
    let stride = 1_u32 << cast(u32, shift)
    let count  = size / stride
    if count < 8 or count > 48 or size % stride or size > module.data.count or base.imm > module.data.count - size
    {
        return false
    }

    let end = base.imm + size
    for ref it in module.relocations where it.offset < end
    {
        if it.offset >= base.imm or base.imm - it.offset < 8
        {
            return false
        }
    }

    for at in module.distances where at < end
    {
        if at >= base.imm or base.imm - at < 4
        {
            return false
        }
    }

    // Nothing but the dispatch can end a turn here with a list, and the index keeps its value until the read.
    var isRead: bool
    for part in chain
    {
        let block = f.blocks[part]
        for at in block.first until block.first + block.count
        {
            let inst = ref f.code[at]
            if traitsOf(inst) & .ReadsList or (not isRead and writesValue(inst) and inst.dst == scale.a)
            {
                return false
            }

            isRead = isRead or at == defs.at[selector]
        }
    }

    // The address and the index must describe the field read on this turn.
    if not isOneOf(chain, defs.block[load.a]) or not isOneOf(chain, defs.block[scale.dst]) or
       defs.at[scale.dst] > defs.at[selector]
    {
        return false
    }

    into.address  = load.a
    into.selector = selector
    into.index    = scale.a
    into.stride   = stride
    into.count    = cast(u32, count)
    into.base     = base.imm
    return true
}

private impl RecordDispatch
{
    mtd findArms(f: *IrFunction, graph: *const FlowGraph, defs: *const Definitions, head, selector: u32)->bool
    {
        reset(ref .reads, f.values.count, 0_u32)
        for ref inst in f.code
        {
            visitReads(f, inst)
            {
                .reads[deref operand] += 1
            }
        }

        for i in .arms.count
        {
            .arms[i] = NoValue
        }

        var at = head
        var count = 0_u32
        while count < 32
        {
            let branch = f.terminatorOf(at)
            if branch.op != .Branch or .reads[branch.dst] != 1
            {
                break
            }

            let eq = defs.instructionOf(f, branch.dst)
            if not eq or eq.op != .Eq or eq.type != .I8 or
               (eq.a != selector and eq.b != selector) or
               defs.block[branch.dst] != at or
               (at != head and (not .onlyCompares(f, at) or graph.predecessorsOf(at).count != 1))
            {
                break
            }

            let value = defs.numberOf(f, eq.a == selector ? eq.b : eq.a, NoValue)
            if value > 255 or .arms[value] != NoValue or branch.b <= at
            {
                return false
            }

            count += 1
            .arms[value] = branch.a
            at = branch.b
        }

        // If a remaining test reads the opcode, it must still run as written.
        if count < 4 or .reads[selector] != count
        {
            return false
        }

        for i in .arms.count where .arms[i] == NoValue
        {
            .arms[i] = at
        }

        return true
    }

    // Tells whether a block after the first comparison only compares: the arms skip it, so nothing else can read its values.
    mtd onlyCompares(f: *const IrFunction, block: u32)->bool
    {
        let part = f.blocks[block]
        if part.count < 2
        {
            return false
        }

        for at in part.first until part.first + part.count - 2
        {
            let inst = ref f.code[at]
            if inst.op != .Const or .reads[inst.dst] != 1
            {
                return false
            }
        }

        return true
    }

    mtd rewrite(f: *IrFunction, graph: *const FlowGraph, table: *const DispatchTable, data: [..] const u8)
    {
        let head  = table.blocks[0]
        let end   = deref f.terminatorOf(head)
        let entry = cast(u32, f.blocks.count)
        for _ in table.count
        {
            discard f.addBlock()
        }

        for i in table.count
        {
            let start  = f.addBlock()
            let record = table.base + cast(u64, i) * table.stride
            f.beginBlock(entry + i)
            let index = f.constant(ref f.code, .I64, i, end.position)
            let same  = f.compute(ref f.code, IrInst{op: .Eq, type: .I64, a: table.index, b: index, position: end.position})
            let other = i + 1 == table.count ? head : entry + i + 1
            f.code.add(IrInst{op: .Branch, dst: same, a: start, b: other, position: end.position})
            f.blocks[entry + i].count = cast(u32, f.code.count) - f.blocks[entry + i].first

            f.beginBlock(start)
            var cursor = index
            var here   = start
            for part, at in table.blocks[0 until table.length]
            {
                // The last block loses its comparison, and each other one keeps its test.
                let origin = f.blocks[part]
                let isLast = at + 1 == table.length
                for place in origin.first until origin.first + origin.count - (isLast ? 2 : 1)
                {
                    var inst = f.code[place]
                    visitReads(f, ref inst)
                    {
                        if deref operand == table.index
                        {
                            deref operand = cursor
                        }
                    }
                    if writesValue(ref inst) and inst.dst == table.index
                    {
                        cursor = table.index
                    }

                    .write(f, inst, table, data, record)
                }

                if isLast
                {
                    break
                }

                var test   = deref f.terminatorOf(part)
                let passed = f.addBlock()
                if test.a == table.blocks[at + 1]
                {
                    test.a = passed
                }
                else
                {
                    test.b = passed
                }

                f.code.add(test)
                f.blocks[here].count = cast(u32, f.code.count) - f.blocks[here].first
                here = passed
                f.beginBlock(here)
            }

            .copyCase(f, graph, table, data, record, .arms[data[record]], head, entry, 0, here)
        }

        for source in graph.predecessorsOf(head)
        {
            let last = f.terminatorOf(source)
            if last.a == head
            {
                last.a = entry
            }

            if last.op == .Branch and last.b == head
            {
                last.b = entry
            }
        }
    }

    mtd write(f: *IrFunction, inst: IrInst, table: *const DispatchTable, data: [..] const u8, record: u64)
    {
        let width = sizeOf(inst.type)
        if inst.op == .Load and inst.a == table.address and isInteger(inst.type) and
           width <= table.stride and inst.imm <= table.stride - width
        {
            var bits = 0_u64
            Swag.memcpy(cast(*u8, ref bits), ref data[record + inst.imm], width)
            f.code.add(IrInst{op: .Const, dst: inst.dst, type: inst.type, imm: bits, position: inst.position})
            return
        }

        f.code.add(inst)
    }

    mtd copyCase(f: *IrFunction, graph: *const FlowGraph, table: *const DispatchTable, data: [..] const u8, record: u64,
                 block, origin, entry, depth, here: u32)
    {
        let part = f.blocks[block]
        if block == origin or depth >= 3 or graph.predecessorsOf(block).count != 1 or part.count > 32 or hasArgumentList(f, part)
        {
            f.code.add(IrInst{op: .Jump, dst: NoValue, a: block == origin ? entry : block})
            f.blocks[here].count = cast(u32, f.code.count) - f.blocks[here].first
            return
        }

        for at in part.first until part.first + part.count - 1
        {
            // A copy: `write` appends to the code that holds the instruction.
            let inst = f.code[at]
            .write(f, inst, table, data, record)
        }

        var last = deref f.terminatorOf(block)
        let successors = successorsOf(ref last)
        if successors.count == 0
        {
            f.code.add(last)
            f.blocks[here].count = cast(u32, f.code.count) - f.blocks[here].first
            return
        }

        // Reserve both targets before writing either of them.
        let first = f.addBlock()
        let second = last.op == .Branch ? f.addBlock() : NoValue
        last.a = first
        last.b = second
        f.code.add(last)
        f.blocks[here].count = cast(u32, f.code.count) - f.blocks[here].first
        f.beginBlock(first)
        .copyCase(f, graph, table, data, record, successors.first, origin, entry, depth + 1, first)
        if second != NoValue
        {
            f.beginBlock(second)
            .copyCase(f, graph, table, data, record, successors.count == 1 ? successors.first : successors.second, origin, entry, depth + 1, second)
        }
    }
}


private func hasArgumentList(f: *const IrFunction, block: IrBlock)->bool
{
    for at in block.first until block.first + block.count
    {
        if traitsOf(ref f.code[at]) & .ReadsList
        {
            return true
        }
    }

    return false
}
