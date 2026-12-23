#global private

using Core

const FirstSource = """\
                    func half(x: s32)->s32
                    {
                        return x / 2
                    }
                    """

const SecondSource = """\
                     #main
                     {
                         var x = 9
                         x = half(x)
                         Swag.print(x)
                     }
                     """

func buildSample(output: NativeOutput, hasDebugInfo = true)->Array!{u8}
{
    let parsed  = ParsedSources.from([FirstSource, SecondSource])
    let exports = [FunctionExport{"half"}]
    let program = expect compileProgram(parsed.sources.toSlice(), {level: .None, hasDebugInfo: hasDebugInfo, exports: exports, native: {output: output, format: .Elf}})
    Swag.require(program.errorCount == 0)
    return program.bytes
}

// The table of the frames finds each function, in order.
#test
{
    for output in [NativeOutput.Executable, NativeOutput.SharedLibrary]
    {
        let bytes  = buildSample(output, false)
        let elf    = ElfReader.open(bytes.toSlice(), output == .Executable ? 2 : 3)
        let index  = elf.section(".eh_frame_hdr")
        let frames = elf.section(".eh_frame")
        let count  = cast(u64, elf.read!{u32}(index.offset + 8))
        Swag.require(elf.find(".debug_line") == 0)
        Swag.require(elf.read!{u32}(index.offset) == 0x3B03_1B01 and index.size == 12 + count * 8)
        Swag.require(index.address + 4 + elf.read!{u32}(index.offset + 4) == frames.address)

        var functionCount: u64
        for ref symbol in elf.symbols(".symtab") where symbol.info & 15 == 2
        {
            functionCount += 1
        }

        Swag.require(count == functionCount)
        var end = 0_u64
        for i in count
        {
            // Each record holds the distance to its function, and its size.
            let start  = index.address + elf.read!{u32}(index.offset + 12 + i * 8)
            let record = elf.read!{u32}(index.offset + 16 + i * 8) - (frames.address - index.address)
            let field  = frames.offset + record + 8
            Swag.require(frames.address + record + 8 + elf.read!{u32}(field) == start)
            Swag.require(start >= end)
            Swag.require(elf.read!{u32}(field - 4) == record + 4)
            end = start + elf.read!{u32}(field + 4)
            discard elf.offsetOf(start, 5)
        }

        var hasSegment: bool
        for ref it in elf.segments
        {
            hasSegment = hasSegment or it.type == 0x6474_E550 and it.address == index.address
        }

        Swag.require(hasSegment)
    }
}

// Each function has its lines, in the source that it comes from.
#test
{
    let bytes   = buildSample(.Executable)
    let elf     = ElfReader.open(bytes.toSlice(), 2)
    var reader  = DwarfReader{elf: ref elf}
    let lines   = reader.lines(["a.swg", "b.swg"])
    let symbols = elf.symbols(".symtab")
    let half    = ref symbols[findSymbol(ref symbols, "half")]
    var seen:   [2] u32     // Lines of each source, one bit each
    var last:   u64
    var isOpen: bool
    for ref it in lines
    {
        Swag.require(not isOpen or it.address >= last)
        isOpen = not it.isEnd
        last   = it.address
        if it.isEnd
        {
            continue
        }

        let isHalf = it.address >= half.value and it.address < half.value + half.size
        Swag.require(isHalf == (it.file == 1) and it.column > 0)
        seen[it.file - 1] |= 1_u32 << it.line
    }

    Swag.require(not isOpen)
    Swag.require(seen[0] == 1 << 3 and seen[1] == (1 << 3 | 1 << 4 | 1 << 5))
}

// An object leaves the addresses of its tables to the linker.
#test
{
    let bytes = buildSample(.Object)
    let elf   = ElfReader.open(bytes.toSlice(), 1)
    Swag.require(elf.find(".eh_frame_hdr") == 0)
    let symbols = elf.symbols(".symtab")
    let frames  = elf.relocations(".rela.eh_frame")
    Swag.require(frames.count > 3 and elf.section(".rela.eh_frame").info == elf.find(".eh_frame"))
    for ref it in frames
    {
        Swag.require(it.type == 2 and symbols[it.symbol].section == elf.find(".text"))
    }

    for ref it, i in elf.relocations(".rela.debug_info")
    {
        const Targets: [2] string = [".debug_abbrev", ".debug_line"]
        let isCode = i > 1
        Swag.require(it.type == (isCode ? 1 : 10))
        Swag.require(symbols[it.symbol].section == elf.find(isCode ? ".text" : Targets[i]))
    }

    let half = ref symbols[findSymbol(ref symbols, "half")]
    var isKnown: bool
    for ref it in elf.relocations(".rela.debug_line")
    {
        isKnown = isKnown or it.type == 1 and it.addend == cast(s64, half.value)
    }

    Swag.require(isKnown)
}

// The same sources give the same bytes.
#test
{
    for output in NativeOutput
    {
        Swag.require(buildSample(output) == buildSample(output))
    }
}

// Two functions that come from the same byte each have its line.
#test
{
    var module: IrModule
    for name in ["one", "two"]
    {
        let b = IrWriter.start(ref module, name, .Void)
        b.emit({op: .Return, type: .Void, dst: NoValue, a: NoValue, position: 5})
    }

    let file    = SourceFile.fromText("a.swg", "abc\ndef\n")
    let sources = [NativeSource{ref file}]
    let bytes   = expect buildNative(ref module, {output: .SharedLibrary, format: .Elf, sources: sources})
    let elf     = ElfReader.open(bytes.toSlice(), 3)
    var reader  = DwarfReader{elf: ref elf}
    let symbols = elf.symbols(".symtab")
    var count   = 0_u32
    for ref it in reader.lines(["a.swg"]) where not it.isEnd
    {
        Swag.require(it.line == 2 and it.column == 2)
        for name in ["one", "two"]
        {
            count += it.address == symbols[findSymbol(ref symbols, name)].value ? 1 : 0
        }
    }

    Swag.require(count >= 2)
}
