#global private

using Core

const ShownSource = """\
                    enum Color: s8 { Red = -1, Green, Blue }
                    struct Point { x, y: s32; name: string; next: maybe *Point }
                    union Mixed { whole: u32; part: f32 }
                    var counter: s64 = 41

                    #[Swag.NoInline]
                    func work(count: s32, scale: f64, point: Point, list: [..] const u8)->f64
                    {
                        var total = scale
                        let color = Color.Blue
                        var mixed = Mixed{whole: 1}
                        var grid: [2, 3] u16 = [[1, 2, 3], [4, 5, 6]]
                        for i in count
                        {
                            let twice = i * 2
                            total += cast(f64, twice)
                            counter += twice
                        }

                        for item in list
                        {
                            var inner = cast(f64, item)
                            total += inner
                        }

                        grid[1, count & 1] = cast(u16, mixed.whole)
                        return total + (color == .Blue ? cast(f64, point.x + grid[1, 0]) : 0.0)
                    }

                    #main
                    {
                        let bytes = [10_u8, 20]
                        Swag.print(work(3, 1.5, Point{x: 1, name: "a"}, bytes))
                    }
                    """

const Compound  = 0x13_u64
const Joined    = 0x17_u64
const Pointer   = 0x0F_u64
const Listed    = 0x01_u64
const Bound     = 0x21_u64
const Choice    = 0x04_u64
const Chosen    = 0x28_u64
const Part      = 0x0D_u64
const Argument  = 0x05_u64
const Variable  = 0x34_u64
const Block     = 0x0B_u64
const Function  = 0x2E_u64

func buildShown(level: OptimizationLevel, output = NativeOutput.Executable, isDebugged = true)->Array!{u8}
{
    let parsed  = ParsedSources.from([ShownSource])
    let exports = [FunctionExport{"work"}]
    let program = expect compileProgram(parsed.sources.toSlice(), {
        lowering: {showsVariables: isDebugged},
        level: level,
        hasDebugInfo: true,
        exports: exports,
        native: {output: output, format: .Elf}})
    Swag.require(program.errorCount == 0)
    return program.bytes
}

// Returns the parts of the code that a record covers.
func rangesOf(records: *const DwarfRecords, index: u32)->Array!{struct { first, last: u64 }}
{
    var result: #returntype
    if let start = records.get(index, DwarfRecords.LowPc)
    {
        result.add({start.bits, start.bits + records.number(index, DwarfRecords.HighPc)})
        return result
    }

    var reader = DwarfReader{elf: records.elf, at: records.elf.section(".debug_ranges").offset + records.number(index, DwarfRecords.Ranges)}
    let base   = records.number(0, DwarfRecords.LowPc)
    for
    {
        let first = reader.next!{u64}()
        let last  = reader.next!{u64}()
        if first == 0 and last == 0
        {
            return result
        }

        Swag.require(last > first)
        result.add({base + first, base + last})
    }
}

// Each variable has its name, its type and a place in the frame, whatever the optimizer does.
#test
{
    for level in OptimizationLevel
    {
        let bytes   = buildShown(level)
        let elf     = ElfReader.open(bytes.toSlice(), 2)
        let records = DwarfRecords.open(ref elf)
        let work    = records.find(Function, "work")
        Swag.require(records.nameOf(records.typeOf(work)) == "f64")

        let point = records.typeOf(records.find(Argument, "point", work))
        Swag.require(records.items[point].tag == Compound and records.number(point, DwarfRecords.Size) == 32)
        Swag.require(records.number(records.find(Part, "y", point), DwarfRecords.Place) == 4)
        let next = records.typeOf(records.find(Part, "next", point))
        Swag.require(records.items[next].tag == Pointer and records.typeOf(next) == point)

        // A text and a slice are an address and a count.
        let text = records.typeOf(records.find(Part, "name", point))
        Swag.require(records.items[text].tag == Compound and records.number(records.find(Part, "count", text), DwarfRecords.Place) == 8)
        let list = records.typeOf(records.find(Argument, "list", work))
        Swag.require(records.nameOf(records.typeOf(records.typeOf(records.find(Part, "buffer", list)))) == "u8")

        let color = records.typeOf(records.find(Variable, "color", work))
        Swag.require(records.items[color].tag == Choice and records.number(color, DwarfRecords.Size) == 1)
        Swag.require(records.number(records.find(Chosen, "Red", color), DwarfRecords.Value) == Swag.U64.Max)
        Swag.require(records.items[records.typeOf(records.find(Variable, "mixed", work))].tag == Joined)

        let grid = records.typeOf(records.find(Variable, "grid", work))
        Swag.require(records.items[grid].tag == Listed and records.items[grid + 1].tag == Bound)
        Swag.require(records.number(grid + 1, DwarfRecords.Count) == 2)
        Swag.require(records.number(records.typeOf(grid) + 1, DwarfRecords.Count) == 3)

        // Every place is below the return address, except for a parameter that the caller holds.
        for name in ["total", "color", "grid", "twice", "inner"]
        {
            let place  = unwrap records.get(records.find(Variable, name, work), DwarfRecords.Location)
            var reader = DwarfReader{elf: ref elf, at: place.bits}
            Swag.require(reader.next!{u8}() == 0x91 and reader.signed() < -8)
        }

        let counter = unwrap records.get(records.find(Variable, "counter"), DwarfRecords.Location)
        Swag.require(counter.count == 9 and elf.read!{u8}(counter.bits) == 3)
        Swag.require(elf.read!{s64}(elf.offsetOf(elf.read!{u64}(counter.bits + 1), 6)) == 41)
    }
}

// A name belongs to the code of its block, which its function contains.
#test
{
    for level in OptimizationLevel
    {
        let bytes   = buildShown(level)
        let elf     = ElfReader.open(bytes.toSlice(), 2)
        let records = DwarfRecords.open(ref elf)
        let work    = records.find(Function, "work")
        for ref it, i in records.items where it.tag == Block
        {
            let around = rangesOf(ref records, it.parent)
            for ref part in rangesOf(ref records, cast(u32, i))
            {
                var isInside: bool
                for ref whole in around
                {
                    isInside = isInside or part.first >= whole.first and part.last <= whole.last
                }

                Swag.require(isInside)
            }
        }

        // The two loops share no code.
        let twice = records.items[records.find(Variable, "twice", work)].parent
        let inner = records.items[records.find(Variable, "inner", work)].parent
        Swag.require(twice != inner and twice != work)
        for ref a in rangesOf(ref records, twice)
        {
            for ref b in rangesOf(ref records, inner)
            {
                Swag.require(a.last <= b.first or b.last <= a.first)
            }
        }
    }
}

// The addresses of an object are left to the linker, and nothing describes a variable when nobody asks for it.
#test
{
    let bytes = buildShown(.Fast, .Object)
    let elf   = ElfReader.open(bytes.toSlice(), 1)
    let symbols = elf.symbols(".symtab")
    let records = DwarfRecords.open(ref elf)
    let place   = records.number(records.find(Variable, "counter"), DwarfRecords.Location) + 1 - elf.section(".debug_info").offset
    var isKnown: bool
    for ref it in elf.relocations(".rela.debug_info") where it.offset == place
    {
        isKnown = it.type == 1 and symbols[it.symbol].section == elf.find(".data")
    }

    Swag.require(isKnown)

    let plain = buildShown(.Fast, isDebugged: false)
    let other = ElfReader.open(plain.toSlice(), 2)
    for ref it in DwarfRecords.open(ref other).items
    {
        Swag.require(it.tag == Function or it.tag == 0x11)
    }
}

// The same sources give the same bytes, and the program does the same.
#test
{
    Swag.require(buildShown(.Full) == buildShown(.Full))
}
