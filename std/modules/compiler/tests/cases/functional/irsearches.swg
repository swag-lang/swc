#global #[Swag.StrictSafety]
#global private

using Core

enum Form
{
    Pair
    Empty
    First
    Last
    FirstNever
    FirstLoops
    Tiny
    Nearby
    Previous
    Offset
    Prefix
    Odd
    Two
    Step
    Mutable
    Counter
    Changed
    SideExit
    Store
    Escapes
    Different
}

// Search a sequence down to zero. A match at the root keeps the first result;
// a zero link gives the other one, with or without a partner still active.
func build(module: *IrModule, form: Form)
{
    var b      = IrWriter.start(module, "search", .I64, [.I64, .I64, .I64, .I64])
    let zero   = b.integer(.I32, 0)
    let one    = b.integer(.I32, 1)
    let mask   = b.integer(.I32, form == .Nearby ? 7 : 15)
    let step   = form == .Step ? b.integer(.I32, 2) : one
    let limit  = b.integer(.I32, form == .Odd ? 7 : form == .Two ? 2 : 8)
    let scale  = b.integer(.I64, 2)
    let table  = b.op(.SlotAddress, .I64, b.slot(form == .Tiny ? 16 : 64))
    let beyond = b.integer(.I32, 1024)
    for i in (form == .Offset ? 5_u32 : 4_u32)
    {
        b.store(.I32, table, zero, i * 4)
    }

    let seed   = b.value(.I32)
    let source = b.op(.And, .I32, b.op(.Truncate, .I32, 0), mask)
    b.copy(seed, form == .First ? mask : form == .Last ? b.integer(.I32, 6) : source)
    let total  = b.value(.I32)
    let index  = b.value(.I32)
    let node   = b.value(.I32)
    let active = b.value(.I8)
    let root   = form == .Empty ? zero : b.integer(.I32, 4)
    if form == .Escapes
    {
        b.copy(node, zero)
    }

    b.copy(total, zero)
    b.copy(index, zero)
    let head  = b.addBlock()
    let check = b.addBlock()
    let start = b.addBlock()
    let loop  = b.addBlock()
    let next  = b.addBlock()
    let tail  = b.addBlock()
    let done  = b.addBlock()
    b.jump(head)
    b.begin(head)
    b.emit({.Add, .I32, seed, seed, form == .Previous ? total : one})
    let probe = b.op(.And, .I32, seed, mask)
    let key   = form == .Nearby ? b.op(.Add, .I32, root, probe) : probe
    b.emit({.Ne, .I32, active, root, zero})
    b.branch(active, check, tail)
    b.begin(check)
    var firstKey = root
    if form == .Prefix
    {
        let address = b.op(.Add, .I64, table, b.op(.ExtendU, .I64, key))
        firstKey = b.op(.Load, .I32, address)
    }

    b.branch(b.op(.Ne, .I32, firstKey, key), start, tail)
    b.begin(start)
    var first = b.op(.Sub, .I32, root, one)
    if form == .FirstNever
    {
        first = b.op(.Select, .I32, first, beyond, imm: b.op(.Eq, .I32, key, one))
    }

    b.emit({.Select, .I32, node, first, zero, imm: b.op(.Ne, .I32, key, zero)})
    b.emit({.Ne, .I32, active, node, zero})
    b.branch(active, loop, tail)
    b.begin(loop)
    let indexOf = b.op(.ExtendU, .I64, node)
    let offset  = b.op(.Shl, .I64, indexOf, scale)
    let place   = b.op(.Add, .I64, table, offset)
    let value   = b.op(.Add, .I32, node, b.op(.Load, .I32, place, imm: form == .Offset ? 4 : 0))
    if form == .Store
    {
        b.store(.I32, table, one)
    }

    let target = form == .Mutable ? seed : form == .Counter ? index : key
    b.branch(b.op(.Ne, .I32, value, target), next, form == .SideExit ? done : tail)
    b.begin(next)
    let smaller = form == .FirstNever ? node
                  : form == .FirstLoops ? b.op(.Select, .I32, node, beyond, imm: b.op(.Eq, .I32, key, one))
                  : b.op(.Sub, .I32, node, one)
    b.emit({.Select, .I32, node, smaller, zero, imm: b.op(.Ne, .I32, node, zero)})
    b.emit({.Ne, .I32, active, node, form == .Different ? one : zero})
    b.branch(active, loop, tail)
    b.begin(tail)
    let add = b.op(.Select, .I32, one, zero, imm: active)
    b.emit({.Add, .I32, total, b.op(.Mul, .I32, total, mask), form == .Changed ? seed : add})
    b.emit({.Add, .I32, index, index, step})
    b.branch(b.op(.LtS, .I32, index, limit), head, done)
    b.begin(done)
    let out = b.op(.Xor, .I32, total, form == .Escapes ? node : seed)
    b.ret(b.op(.ExtendU, .I64, out))
}

#test
{
    for form in Form
    {
        var module: IrModule
        build(ref module, form)
        requireValid(ref module)
        let source  = module
        var graph: FlowGraph
        var pairs: SearchPairs
        let changed = pairs.run(ref module.functions[0], ref graph, [])
        let name    = Format.toString("%", form)
        Swag.require(changed == (form <= .FirstLoops), name.toString())
        requireValid(ref module)
        if form == .FirstNever or form == .FirstLoops
        {
            // Search one stays at item three. Search two would leave the table at
            // once or on its next step. Running out of steps is expected. An early
            // stop with steps left means the interpreter saw an invalid access.
            var run = IrInterpreter{module: ref module, steps: 1000}
            discard run.run(0, [0_u64, 0, 0, 0])
            Swag.require(run.trap == GaveUp and run.steps == 0, name.toString())
        }
        else
        {
            Swag.require(checkModule(ref module, ref source), name.toString())
        }
    }
}
