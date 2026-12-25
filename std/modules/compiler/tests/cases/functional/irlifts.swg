#global private

using Core

const Nodes    = 64_u32
const NodeSize = 16_u32
const Tree     = 16_u64

// Tells what the search does at a node: its number is at its start, then a weight and the two next nodes.
enum LiftShape
{
    Search      // One way goes to the left, the other to the right
    Known       // One of the two was read before the test
    Factor      // The place comes from a product
    Rare        // An equality chooses, which is rare
    Next        // One way reads the node after
    Partial     // The array has room for a part of a node at its end
    Unread      // Nothing reads the last node before the choice
    Byte        // Only one byte of the node is read before
    Writing     // One way writes the node
}

const FirstRefused = LiftShape.Rare

func buildSearch(b: *IrBuilder, shape: LiftShape)
{
    b.module.data.resize(cast(u64, Nodes * NodeSize) + Tree * 2)
    b.module.variables.add(IrVariable{Tree, cast(u64, Nodes * NodeSize) + (shape == .Partial ? 5 : 1), 8, false})
    discard b.begin("search", .I64, [.I64, .I64, .I64, .I64])
    let tree = b.emit(.GlobalAddress, .I64, .I64, NoValue, NoValue, Tree)
    let key  = b.emit(.Truncate, .I32, .I32, 0)
    let node = b.value(.I32)
    let at   = b.value(.I64)
    let sum  = b.value(.I64)
    let turn = b.value(.I64)
    let loop = b.newBlock()
    let yes  = b.newBlock()
    let no   = b.newBlock()
    let next = b.newBlock()
    let done = b.newBlock()
    b.copy(turn, b.constant(.I64, 0))
    b.copy(sum, turn)
    b.copy(at, tree)
    b.jump(loop)
    b.enter(loop)
    let number = b.load(shape == .Byte ? .I8 : .I32, shape == .Unread ? tree : at, 0)
    let wide   = shape == .Byte ? b.emit(.ExtendU, .I32, .I32, number) : number
    let early  = shape == .Known ? b.load(.I32, at, 8) : NoValue
    b.branch(b.compare(shape == .Rare ? .Eq : .LtU, .I32, key, wide), yes, no)
    b.enter(yes)
    b.copy(node, shape == .Known ? early : b.load(.I32, at, shape == .Next ? 24 : 8))
    b.jump(next)
    b.enter(no)
    if shape == .Writing
    {
        b.store(.I32, at, key, 4)
    }

    b.copy(node, b.load(.I32, at, 12))
    b.jump(next)
    b.enter(next)
    let far    = b.emit(.ExtendU, .I64, .I64, node)
    let offset = shape == .Factor ? b.binary(.Mul, .I64, far, b.constant(.I64, NodeSize)) : b.binary(.Shl, .I64, far, b.constant(.I64, 4))
    b.copy(at, b.binary(.Add, .I64, tree, offset))
    b.copy(sum, b.binary(.Add, .I64, b.binary(.Mul, .I64, sum, b.constant(.I64, 31)), far))
    if shape != .Unread and shape != .Byte
    {
        b.copy(sum, b.binary(.Add, .I64, sum, b.emit(.ExtendU, .I64, .I64, b.load(.I32, at, 4))))
    }

    b.copy(turn, b.binary(.Add, .I64, turn, b.constant(.I64, 1)))
    b.branch(b.compare(.LtU, .I64, turn, b.constant(.I64, 40)), loop, done)
    b.enter(done)
    b.ret(.I64, sum)
}

// The two ways become a choice between numbers when the loop reads the node anyway.
#test
{
    for shape in LiftShape
    {
        var b: IrBuilder
        buildSearch(ref b, shape)
        for i in Nodes
        {
            let fields = [(i * 37) % 97, i * 5 + 1, (i * 11 + 3) % (Nodes - 1), (i * 29 + 7) % (Nodes - 1)]
            for field, n in fields
            {
                Memory.copy(ref b.module.data[Tree + i * NodeSize + n * 4], ref field, 4)
            }
        }

        Swag.require(verifyModule(ref b.module).isValid(), verifyModule(ref b.module).message)
        var module = b.module
        var places:    Array!{KeptPlace}
        var graph:     FlowGraph
        var lifter:    LoadLifter
        var converter: IfConverter
        for ref it in module.variables
        {
            places.add(KeptPlace{it.offset, it.size})
        }

        let function = ref module.functions[0]
        graph.build(function)
        graph.findLoops()
        let isLifted = lifter.run(function, places.toSlice(), ref graph)
        let isWanted = shape < FirstRefused
        Swag.require(isLifted == isWanted, Format.toString("%", shape).toString())
        Swag.require(verifyModule(ref module).isValid(), verifyModule(ref module).message)
        if isLifted
        {
            graph.forgetValues()
            Swag.require(converter.run(function, ref graph, isLate: true), Format.toString("choice %", shape).toString())
            Swag.require(verifyModule(ref module).isValid(), verifyModule(ref module).message)
        }

        let plain = compileVariant(ref b.module, 0)
        let fast  = compileVariant(ref module, 0)
        for key in 0_u64 until 100
        {
            Swag.require(plain.call(0, key, 0, 0, 0) == fast.call(0, key, 0, 0, 0), Format.toString("% %", shape, key).toString())
        }
    }
}
