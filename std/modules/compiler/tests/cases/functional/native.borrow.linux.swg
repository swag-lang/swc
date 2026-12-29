#global if #os == Swag.TargetOs.Linux
#global private

using Core

const Writes = """

    var data: [64] u8
    #[Swag.NoInline]
    func fill(value: u8)
    {
        for i in data.count { data[i] = value }
        Swag.memset(ref data[32], 0, 32)
    }
    #main
    {
        fill(7)
        Swag.print(data[0], data[32])
    }

    """

// A write to a global can only conflict with a value that some call holds. An object file does not see all its callers.
#test
{
    for alone in [true, false]
    {
        let parsed  = ParsedSources.from([Writes])
        var lowered = lowerSources(parsed.sources.toSlice(), {isFile: true, safety: {borrows: true}})
        Swag.require(lowered.errorCount == 0)
        var options: ProgramOptions
        if not alone
        {
            options.native.output = .Object
            options.exports       = [FunctionExport{"fill"}]
        }

        let program = expect finishProgram(ref lowered, parsed.sources.toSlice(), options)
        var found   = false
        for code in lowered.module.functions where code.name == "fill"
        {
            found = true
            var hasCall = false
            for inst in code.code where inst.op == .Call
            {
                hasCall = true
            }

            Swag.require(hasCall != alone)
        }

        Swag.require(found)
        if alone
        {
            let directory = ElfDirectory.create()
            let process   = expect Env.runProcess(directory.add("program", program.bytes.toSlice()).toString())
            Swag.require(process.exitCode() == 0 and process.standardOutput() == "70")
        }
    }
}

// The write is in a different function from the one that holds the value.
#test
{
    const Source = """

        struct Item { first, second: u64 }
        var item = Item{11, 12}
        #[Swag.NoInline]
        func change() { item.first = 19 }
        #[Swag.NoInline]
        func read(value: Item)->u64
        {
            change()
            return value.first
        }
        #main { Swag.print(read(item)) }

        """
    let parsed  = ParsedSources.from([Source])
    let program = expect compileProgram(parsed.sources.toSlice(), {lowering: {safety: {borrows: true}}})
    Swag.require(program.errorCount == 0)
    let directory = ElfDirectory.create()
    let process   = expect Env.runProcess(directory.add("program", program.bytes.toSlice()).toString())
    Swag.require(process.exitCode() != 0)
    let message = process.standardError()
    Swag.require(Utf8.contains(cast([..] const u8, message), "conflicts with the 16 bytes borrowed"), message)
}
