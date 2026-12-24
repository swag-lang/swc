#global internal

using Core

// Adds the calls of the entries of one kind. Each test is between two calls that report it.
func addCalls(program: *LoweredProgram, function: *IrFunction, block: u32, kind: EntryKind, runtime: *const NativeRuntime, sources: [..] const LoweringSource)
    where ends function.arguments
    where ends function.code
    where ends function.values
    where ends program.module.variables
{
    func add(function: *IrFunction, block, callee: u32)
    {
        function.emit(block, IrInst{op: .Call, type: .Void, dst: NoValue, a: callee, b: 0, position: NoValue})
    }

    let isReported = kind == .Test and runtime.begin != NoValue
    for entry in program.entries where entry.kind == kind
    {
        if isReported
        {
            let module = ref program.module
            let name   = nameOfTest(sources, entry.position)
            let place  = module.data.count
            module.data.add(cast([..] const u8, name.toString()))
            module.data.add(0)
            if not module.variables.isEmpty()
            {
                module.variables.add(IrVariable{place, name.length + 1, 1, true})
            }

            let text  = function.addValue(.I64)
            let count = function.addValue(.I64)
            let first = cast(u32, function.arguments.count)
            function.arguments.add([text, count])
            function.emit(block, IrInst{op: .GlobalAddress, type: .I64, dst: text, a: NoValue, b: NoValue, position: NoValue, imm: place})
            function.emit(block, IrInst{op: .Const, type: .I64, dst: count, a: NoValue, b: NoValue, position: NoValue, imm: name.length})
            function.emit(block, IrInst{op: .Call, type: .Void, dst: NoValue, a: runtime.begin, b: first, position: NoValue, imm: 2})
        }

        add(function, block, entry.function)
        if isReported
        {
            add(function, block, runtime.end)
        }
    }

    if isReported
    {
        add(function, block, runtime.finish)
    }
}

// Names a test by the file and the line of its `#test`, from its position in the program.
func nameOfTest(sources: [..] const LoweringSource, position: u32)->String
{
    var first = 0_u32
    for ref source in sources where position != NoValue
    {
        let next = first + cast(u32, source.file.count()) + 1
        if position < next
        {
            let line = (cast #unconst (*SourceFile, source.file)).locationOf(position - first).line
            return Format.toString("%:%", Path.fileName(source.file.path), line)
        }

        first = next
    }

    return "test"
}
