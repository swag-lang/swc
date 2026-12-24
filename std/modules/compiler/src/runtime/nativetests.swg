#global internal

using Core

// Tells where the data hold the texts of a test.
private struct TestText
{
    at:    u64     // Its path, which its tag follows
    name:  u64
    count: u64     // Size of its name
}

// Adds the calls of the entries of one kind, and returns the block that follows them.
//
// Each test is between two calls that report it. The arguments of the process can choose some of them, by the path
// and the tag that the file holds for each one.
func addCalls(program: *LoweredProgram, function: *IrFunction, block: u32, kind: EntryKind, runtime: *const NativeRuntime, sources: [..] const LoweringSource)->u32
    where ends function.arguments
    where ends function.blocks
    where ends function.code
    where ends function.values
    where ends program.module.variables
{
    let isReported = kind == .Test and runtime.begin != NoValue
    if not isReported
    {
        for entry in program.entries where entry.kind == kind
        {
            addCall(function, block, entry.function)
        }

        return block
    }

    // The path, the tag and the name of each test, each one followed by a zero.
    let module = ref program.module
    let start  = module.data.count
    var names: Array!{TestText}
    for entry in program.entries where entry.kind == .Test
    {
        let name = nameOfTest(sources, entry.position)
        let at   = module.data.count
        for text in [pathOfTest(sources, entry.position), entry.tag, name.toString()]
        {
            module.data.add(cast([..] const u8, text))
            module.data.add(0)
        }

        names.add({at, module.data.count - name.length - 1, name.length})
    }

    if not module.variables.isEmpty()
    {
        module.variables.add(IrVariable{start, module.data.count - start, 1, true})
    }

    addTextCall(function, block, runtime.choose, start, module.data.count - start)
    var current = block
    var test    = 0_u64
    for entry in program.entries where entry.kind == .Test
    {
        let place  = names[test]
        let answer = function.addValue(.I8)
        let runs   = function.addBlock()
        let next   = function.addBlock()
        addTextCall(function, current, runtime.chosen, place.at, 0, answer)
        function.emit(current, IrInst{op: .Branch, type: .I8, dst: answer, a: runs, b: next, position: NoValue})
        function.beginBlock(runs)
        addTextCall(function, runs, runtime.begin, place.name, place.count)
        addCall(function, runs, entry.function)
        addCall(function, runs, runtime.end)
        function.emit(runs, IrInst{op: .Jump, type: .Void, dst: NoValue, a: next, b: NoValue, position: NoValue})
        function.beginBlock(next)
        current = next
        test    += 1
    }

    addCall(function, current, runtime.finish)
    return current
}

private func addCall(function: *IrFunction, block, callee: u32)
{
    function.emit(block, IrInst{op: .Call, type: .Void, dst: NoValue, a: callee, b: 0, position: NoValue})
}

// Calls a function that takes the address of a text in the data, and a number. `answer` receives its result, if any.
private func addTextCall(function: *IrFunction, block, callee: u32, place, count: u64, answer = NoValue)
{
    let text   = function.addValue(.I64)
    let number = function.addValue(.I64)
    let first  = cast(u32, function.arguments.count)
    function.arguments.add([text, number])
    function.emit(block, IrInst{op: .GlobalAddress, type: .I64, dst: text, a: NoValue, b: NoValue, position: NoValue, imm: place})
    function.emit(block, IrInst{op: .Const, type: .I64, dst: number, a: NoValue, b: NoValue, position: NoValue, imm: count})
    function.emit(block, IrInst{op: .Call, type: answer == NoValue ? IrType.Void : .I8, dst: answer, a: callee, b: first, position: NoValue, imm: 2})
}

// Names a test by the file and the line of its `#test`, from its position in the program.
func nameOfTest(sources: [..] const LoweringSource, position: u32)->String
{
    let place = placeOfTest(sources, position)
    if let source = place.source
    {
        let line = (cast #unconst (*SourceFile, source.file)).locationOf(place.start).line
        return Format.toString("%:%", Path.fileName(source.file.path), line)
    }

    return "test"
}

// Returns the path of the file of a test, from its position in the program, or nothing.
func pathOfTest(sources: [..] const LoweringSource, position: u32)->string
{
    let place = placeOfTest(sources, position)
    return place.source ? place.source.file.path.toString() : ""
}

private struct TestPlace
{
    source: maybe *const LoweringSource     // Source that holds it, or null
    start:  u32     // Where it starts there
}

private func placeOfTest(sources: [..] const LoweringSource, position: u32)->TestPlace
{
    var first = 0_u32
    for ref source in sources where position != NoValue
    {
        let next = first + cast(u32, source.file.count()) + 1
        if position < next
        {
            return {source, position - first}
        }

        first = next
    }

    return {}
}
