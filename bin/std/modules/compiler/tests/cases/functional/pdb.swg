#global private

using Core

const BlockSize = 4096_u64

// Reads the parts of a `.pdb` file, each one in its blocks.
func partsOf(file: [..] const u8)->Array!{Array!{u8}}
{
    func read(file: [..] const u8, list: [..] const u8, size: u64)->Array!{u8}
    {
        var result: #returntype
        var left = size
        var at   = 0_u64
        while left
        {
            let start = Math.readLittleEndian!{u32}(list, at) * BlockSize
            let count = Math.min(left, BlockSize)
            result.add(file[start until start + count])
            left -= count
            at   += 4
        }

        return result
    }

    Swag.require(cast(string, file[until 24]) == "Microsoft C/C++ MSF 7.00")
    Swag.require(file.count == Math.readLittleEndian!{u32}(file, 40) * BlockSize)
    let root      = Math.readLittleEndian!{u32}(file, 52) * BlockSize
    let directory = read(file, file[root until root + BlockSize], Math.readLittleEndian!{u32}(file, 44))
    let count     = Math.readLittleEndian!{u32}(directory.toSlice(), 0)
    var list      = 4 + count * 4_u64
    var result: #returntype
    for i in count
    {
        let size = cast(u64, Math.readLittleEndian!{u32}(directory.toSlice(), 4 + i * 4_u64))
        result.add(read(file, directory[list until directory.count], size))
        list += (size + BlockSize - 1) / BlockSize * 4
    }

    Swag.require(list == directory.count)
    return result
}

// Returns the lines of the function that starts at `start` in the code, each one after its distance to the start.
func linesOf(module: [..] const u8, start: u32)->String
{
    // The symbols end at the first group of lines. Every record is a multiple of four bytes.
    var at = 4_u64
    while Math.readLittleEndian!{u16}(module, at + 2) != 0x114C
    {
        at += Math.readLittleEndian!{u16}(module, at) + 2_u64
    }

    at += Math.readLittleEndian!{u16}(module, at) + 2_u64
    var result: String
    while Math.readLittleEndian!{u32}(module, at) == 0xF2
    {
        let size = Math.readLittleEndian!{u32}(module, at + 4)
        if Math.readLittleEndian!{u32}(module, at + 8) == start
        {
            for i in Math.readLittleEndian!{u32}(module, at + 24)
            {
                let line = at + 32 + i * 8_u64
                result.appendFormat("%:% ", Math.readLittleEndian!{u32}(module, line) ? "+" : "0", Math.readLittleEndian!{u32}(module, line + 4) & 0xFF_FFFF)
            }
        }

        at += size + 8_u64
    }

    return result
}

func compile(source: *SourceFile, debugName: string)->CompiledProgram
{
    var syntax: SyntaxUnit
    syntax.parse(source)
    return expect compileProgram([LoweringSource{source, ref syntax}], {level: .None, hasDebugInfo: true, native: {output: .Executable, format: .Pe, debugName: debugName}})
}

// A debugger finds the file from the program, then a function from its name, then its lines.
#test
{
    var source  = SourceFile.fromText("a.swg", "#[Swag.NoInline]\nfunc half(x: s32)->s32\n{\n    let y = x / 2\n    return y * y\n}\n\n#main { Swag.print(half(6)) }\n")
    let program = compile(ref source, "a.pdb")
    let file    = PeReader.openImage(program.bytes.toSlice())
    let parts   = partsOf(program.debugFile.toSlice())
    let entry   = file.offsetOf(file.directory(6).address)
    let link    = cast(u64, file.read!{u32}(entry + 24))
    Swag.require(file.directory(6).size == 28 and file.read!{u32}(entry + 12) == 2)
    Swag.require(cast(string, file.bytes[link until link + 4]) == "RSDS" and file.text(link + 24) == "a.pdb")

    let identity = file.bytes[link + 4 until link + 20]
    Swag.require(parts[1][12 until 28] == identity and identity != [0_u8, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0])

    // A public symbol gives the place of the function in the code, after the kind of the symbol.
    let records = parts[9].toSlice()
    let symbol  = Utf8.indexOf(records, "half")
    Swag.require(symbol != Swag.U64.Max and Math.readLittleEndian!{u16}(records, symbol - 12) == 0x110E)
    let lines = linesOf(parts[6].toSlice(), Math.readLittleEndian!{u32}(records, symbol - 6))
    Swag.require(lines == "0:4 +:5 " or lines == "0:4 +:4 +:5 ", lines.toString())
}

// The same program gives the same files, and another one is not mistaken for it.
#test
{
    var first  = SourceFile.fromText("a.swg", "#main { Swag.print(1) }\n")
    var second = SourceFile.fromText("a.swg", "\n#main { Swag.print(1) }\n")
    let one    = compile(ref first, "a.pdb")
    let again  = compile(ref first, "a.pdb")
    let other  = compile(ref second, "a.pdb")
    Swag.require(one.bytes.toSlice() == again.bytes.toSlice() and one.debugFile.toSlice() == again.debugFile.toSlice())
    Swag.require(one.bytes.toSlice() != other.bytes.toSlice())

    // Without a name for the file, the program refers to none.
    let bare = compile(ref first, "")
    Swag.require(bare.debugFile.isEmpty() and PeReader.openImage(bare.bytes.toSlice()).directory(6).size == 0)
}
