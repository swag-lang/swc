#global private

using Core

const IsCode     = 0x6050_0020_u32
const IsConstant = 0x4040_0040_u32
const IsVariable = 0xC040_0040_u32
const IsShared   = 0x0000_1000_u32     // Other objects can have the same section

struct CoffField
{
    offset, symbol: u32
    kind: u16
}

struct CoffSection
{
    name:      string
    flags:     u32
    bytes:     [..] const u8        = []
    fields:    [..] const CoffField = []
    selection: u8     // How to choose between the sections with the same first symbol
}

struct CoffSymbol
{
    name:    string
    value:   u32
    section: u16
    storage: u8 = 2
    other:   u32     // Symbol to use in place of a weak one
}

// Writes an object as a compiler of C does. Symbol `2 * i` stands for section `i`, then the others follow, weak ones
// taking two places.
func buildCoff(sections: [..] const CoffSection, symbols: [..] const CoffSymbol)->Array!{u8}
{
    var result: #returntype
    var names:  Array!{u8}
    var count  = cast(u32, sections.count * 2)
    var places = 20 + sections.count * 40
    for ref it in sections
    {
        places += it.bytes.count + it.fields.count * 10
    }

    for ref it in symbols
    {
        count += it.storage == 105 ? 2 : 1
    }

    result.addLittleEndian(0x8664_u16)
    result.addLittleEndian(cast(u16, sections.count))
    result.addLittleEndian(0_u32)
    result.addLittleEndian(cast(u32, places))
    result.addLittleEndian(count)
    result.addLittleEndian(0_u32)
    var next = cast(u32, 20 + sections.count * 40)
    for ref it in sections
    {
        addName(ref result, it.name)
        result.addLittleEndian(0_u64)
        result.addLittleEndian(cast(u32, it.bytes.count))
        result.addLittleEndian(next)
        next += cast(u32, it.bytes.count)
        result.addLittleEndian(next)
        next += cast(u32, it.fields.count * 10)
        result.addLittleEndian(0_u32)
        result.addLittleEndian(cast(u16, it.fields.count))
        result.addLittleEndian(0_u16)
        result.addLittleEndian(it.flags)
    }

    for ref it in sections
    {
        result.add(it.bytes)
        for ref field in it.fields
        {
            result.addLittleEndian(field.offset)
            result.addLittleEndian(field.symbol)
            result.addLittleEndian(field.kind)
        }
    }

    for ref it, i in sections
    {
        let own = CoffSymbol{it.name, 0, cast(u16, i + 1), 3, 0}
        addSymbol(ref result, ref own, 1)
        result.addLittleEndian(cast(u32, it.bytes.count))
        result.addLittleEndian(cast(u16, it.fields.count))
        result.addLittleEndian(0_u64)
        result.add(it.selection)
        result.add([0_u8, 0, 0])
    }

    for ref it in symbols
    {
        addSymbol(ref result, it, it.storage == 105 ? 1 : 0)
        if it.storage == 105
        {
            result.addLittleEndian(it.other)
            result.addLittleEndian(3_u32)
            result.addLittleEndian(0_u64)
            result.addLittleEndian(0_u16)
        }
    }

    result.addLittleEndian(4_u32)
    return result
}

func addName(bytes: *Array!{u8}, name: string)
{
    Swag.require(name.count <= 8)
    let end = bytes.count + 8
    bytes.add(cast([..] const u8, name))
    bytes.resize(end)
}

func addSymbol(bytes: *Array!{u8}, symbol: *const CoffSymbol, extra: u8)
{
    addName(bytes, symbol.name)
    bytes.addLittleEndian(symbol.value)
    bytes.addLittleEndian(symbol.section)
    bytes.addLittleEndian(0_u16)
    bytes.add(symbol.storage)
    bytes.add(extra)
}

// Writes the short form of an import, by its name or by its number.
func buildShortImport(symbol, library: string, ordinal: u16 = 0)->Array!{u8}
{
    var result: #returntype
    result.addLittleEndian(0xFFFF_0000_u32)
    result.addLittleEndian(0x8664_0000_u32)
    result.addLittleEndian(0_u32)
    result.addLittleEndian(cast(u32, symbol.count + library.count + 2))
    result.addLittleEndian(ordinal)
    result.addLittleEndian(ordinal ? 0_u16 : 1 << 2)
    for text in [symbol, library]
    {
        result.add(cast([..] const u8, text))
        result.add(0_u8)
    }

    return result
}

func addFile(work: *DriverWorkspace, name: string, bytes: [..] const u8)
{
    work.add(name, cast(string, bytes))
}

func readFile(work: *DriverWorkspace, name: string)->Array!{u8} => expect File.readAllBytes(Path.combine(work.directory, name))

const Provider = """

    #global public
    const Names: [3] string = ["zero", "one", "two"]
    var total = 5

    #[Swag.Foreign("ucrtbase", callconv: .C)]
    func abs(value: s32)->s32

    #[Swag.CallingConvention(.C)]
    {
    func lengthOf(index: s32)->s32 => cast(s32, Names[index].count)
    func addTo(value: s32)->s32 { total += abs(value)
        return total }
    }

    """

const Consumer = """

    #[Swag.Foreign("provider", link: "%", callconv: .C)]
    {
    func lengthOf(index: s32)->s32
    func addTo(value: s32)->s32
    }

    #[Swag.CallingConvention(.C)]
    public func all()->s32 => addTo(-3) * 100 + lengthOf(2) * 10 + 4

    #main { Swag.print(all(), "\\n") }

    """

// A program for Windows holds the functions of an archive or of an object that this compiler wrote.
#test
{
    var work: DriverWorkspace
    work.add("provider.swg", Provider)
    for file, i in ["provider.lib", "provider.obj"]
    {
        let source = Format.toString("use%.swg", i)
        work.add(source, Format.toString(Consumer, file))
        work.require(Format.toString("build -f provider.swg --os windows -ak % -od . -s", i ? "object" : "static-library"), "exit 0\n")
        for configuration in ["devmode", "release"]
        {
            work.require(Format.toString("build -f % --os windows -bc % -od out -s", source, configuration), "exit 0\n")
            let bytes   = readFile(ref work, Format.toString("out/use%.exe", i))
            let imports = PeReader.openImage(bytes.toSlice()).imports()
            Swag.require(Utf8.contains(cast([..] const u8, imports), "ucrtbase.dll:abs "), imports.toString())
            if #os == Swag.TargetOs.Windows
            {
                work.require(Format.toString("run -f % -bc % -od out -s", source, configuration), "834\nexit 0\n")
            }
        }

        // A shared library holds them too.
        work.require(Format.toString("build -f % --os windows -ak shared-library -od out -s", source), "exit 0\n")
        let bytes = readFile(ref work, Format.toString("out/use%.dll", i))
        Swag.require(PeReader.openImage(bytes.toSlice()).lookUp("all") != 0)
    }
}

const Mark = "FIELDS: "

// mov eax, [distance], ret, then call distance, ret.
const Returns: [16] u8 = [0x8B, 0x05, 0, 0, 0, 0, 0xC3, 0x90, 0xE8, 0, 0, 0, 0, 0xC3, 0x90, 0x90]

// Each form of address, each kind of symbol and each kind of import has its place.
#test
{
    const ImageBase     = 0x1_4000_0000_u64
    const Zeros: [8] u8 = [0, 0, 0, 0, 0, 0, 0, 0]

    var fields: Array!{u8}
    fields.add(cast([..] const u8, Mark))
    for i in 8
    {
        fields.addLittleEndian(i == 0 ? 4_u64 : 0)
    }

    // The first symbols are those of the four sections, on two places each.
    let first = buildCoff([
        CoffSection{".text", IsCode, Returns, [CoffField{2, 10, 4}, CoffField{9, 14, 4}], 0},
        CoffSection{".rdata", IsConstant, fields.toSlice(), [
            CoffField{8, 10, 1},          // The shared variable, and 4 bytes
            CoffField{16, 8, 3},          // The function, from the first byte of the file
            CoffField{24, 11, 1},         // The weak symbol
            CoffField{32, 13, 1},         // The common variable
            CoffField{40, 15, 1},         // The slot of the first import
            CoffField{48, 16, 1},         // The slot of the second one
            CoffField{56, 8, 10},         // The number of the section of the function
            CoffField{64, 9, 1}], 0},     // A function of the other object
        CoffSection{".data$b", IsVariable | IsShared, cast([..] const u8, "SHARED: "), [], 2},
        CoffSection{".CRT$XCU", IsConstant, Zeros, [CoffField{0, 8, 1}], 0}],
                          [
                              CoffSymbol{"run", 0, 1},
                              CoffSymbol{"other", 0, 0},
                              CoffSymbol{"shared", 0, 3},
                              CoffSymbol{"weak", 0, 0, 105, 8},
                              CoffSymbol{"common", 4, 0},
                              CoffSymbol{"abc", 0, 0},
                              CoffSymbol{"__imp_ab", 0, 0},
                              CoffSymbol{"__imp_n", 0, 0}])
    let second = buildCoff([
        CoffSection{".text", IsCode, Returns, [CoffField{2, 6, 4}], 0},
        CoffSection{".data$a", IsVariable, cast([..] const u8, "BEFORE: "), [], 0},
        CoffSection{".data$b", IsVariable | IsShared, cast([..] const u8, "SHARED: "), [], 2}],
                           [CoffSymbol{"shared", 0, 3}, CoffSymbol{"other", 8, 1}, CoffSymbol{"common", 64, 0}])

    var work: DriverWorkspace
    addFile(ref work, "first.obj", first.toSlice())
    addFile(ref work, "second.obj", second.toSlice())
    addFile(ref work, "abc.lib", buildShortImport("abc", "some.dll").toSlice())
    addFile(ref work, "ab.lib", buildShortImport("ab", "some.dll").toSlice())
    addFile(ref work, "n.lib", buildShortImport("n", "other.dll", 12).toSlice())
    work.add("use.swg", """

        #foreignlib("second.obj")
        #foreignlib("abc.lib")
        #foreignlib("ab.lib")
        #foreignlib("n.lib")
        #[Swag.Foreign("x", link: "first.obj", callconv: .C)]
        func run()->s32
        #main { discard run() }

        """)
    work.require("build -f use.swg --os windows -od out -s", "exit 0\n")
    let bytes = readFile(ref work, "out/use.exe")
    let text  = bytes.toSlice()
    let file  = PeReader.openImage(text)
    let at    = Utf8.indexOf(text, Mark)
    Swag.require(at != Swag.U64.Max)

    // Only one of the shared variables stays, after what comes first in the order of the names.
    let shared = Utf8.indexOf(text, "SHARED: ")
    Swag.require(shared != Swag.U64.Max and not Utf8.contains(text[shared + 1 until text.count], "SHARED: "))
    Swag.require(Utf8.indexOf(text, "BEFORE: ") < shared)
    Swag.require(file.offsetOf(file.read!{u64}(at + 8) - ImageBase) == shared + 4)

    // The function reads the shared variable, then a jump leads to the import.
    let run   = file.read!{u32}(at + 16)
    let place = file.offsetOf(run)
    Swag.require(file.read!{u8}(place) == 0x8B)
    Swag.require(file.offsetOf(run + 6 + file.read!{u32}(place + 2)) == shared)
    let jump = file.offsetOf(run + 13 + file.read!{u32}(place + 9))
    Swag.require(file.read!{u16}(jump) == 0x25FF)

    // Nothing defines the weak symbol, and the largest common variable gives its size.
    Swag.require(file.read!{u64}(at + 24) == ImageBase + run)
    Swag.require((file.read!{u64}(at + 32) & 31) == 0)
    Swag.require(file.read!{u16}(at + 56) == 1 + sectionAt(ref file, run))
    Swag.require(file.offsetOf(file.read!{u64}(at + 64) - ImageBase) != place)

    // The first import has a name, and the second one has a number.
    let named  = file.read!{u64}(file.offsetOf(file.read!{u64}(at + 40) - ImageBase))
    let number = file.read!{u64}(file.offsetOf(file.read!{u64}(at + 48) - ImageBase))
    Swag.require(file.text(file.offsetOf(named) + 2) == "ab" and number == (1_u64 << 63 | 12))

    // The loader moves each address.
    let moved = file.moved()
    Swag.require(moved.count >= 7)
}

func sectionAt(file: *const PeReader, address: u64)->u64
{
    for ref it, i in file.sections where address >= it.address and address < it.address + it.size
    {
        return i
    }

    return Swag.U64.Max
}

// Returns an object whose function `run` has one address, of `symbol`.
func buildCall(name: string, flags: u32, kind: u16, symbol: string)->Array!{u8}
{
    return buildCoff([CoffSection{name, flags, Returns, [CoffField{1, 3, kind}], 0}], [CoffSymbol{"run", 0, 1}, CoffSymbol{symbol, 0, 0}])
}

// What cannot be linked says why.
#test
{
    var work: DriverWorkspace
    work.add("text.lib", "not an archive")
    addFile(ref work, "missing.obj", buildCall(".text", IsCode, 4, "missing").toSlice())
    addFile(ref work, "low.obj", buildCall(".text", IsCode, 2, "run").toSlice())
    addFile(ref work, "ctors.obj", buildCall(".ctors", IsConstant, 1, "run").toSlice())
    let again = buildCoff([CoffSection{".text", IsCode, Returns, [], 0}], [CoffSymbol{"run", 0, 1}, CoffSymbol{"missing", 0, 1}])
    addFile(ref work, "again.obj", again.toSlice())
    const Cases: [..] const struct {link, more, message: string} = [
        {link: "none.lib",    more: "",          message: "the archive 'none.lib' cannot be read"},
        {link: "text.lib",    more: "",          message: "'text.lib' is not an object for Windows on x86-64"},
        {link: "missing.obj", more: "",          message: "'missing.obj' needs 'missing', which no archive and no library defines"},
        {link: "missing.obj", more: "again.obj", message: "'missing.obj' and 'again.obj' both define 'run'"},
        {link: "low.obj",     more: "",          message: "'low.obj' only works in the first gigabytes of the memory"},
        {link: "ctors.obj",   more: "",          message: "'ctors.obj' has the constructors of MinGW"}]
    for ref it in Cases
    {
        let more = it.more.count ? Format.toString("#foreignlib(\"%\")\n", it.more) : String{}
        work.add("use.swg", Format.toString("%#[Swag.Foreign(\"x\", link: \"%\", callconv: .C)]\nfunc run()\n#main { run() }\n", more, it.link))
        let actual = work.run("build -f use.swg --os windows -od out")
        Swag.require(Utf8.contains(cast([..] const u8, actual), it.message), actual.toString())
    }
}

// Returns the functions of each list that a program for Windows calls, by the code that reads the list.
func listCalled(file: *const PeReader)->Array!{Array!{u64}}
{
    const ImageBase = 0x1_4000_0000_u64
    var result: #returntype
    for ref text in file.sections where text.flags & 0x20 != 0
    {
        for i in Math.max(text.fileSize, 17) - 17
        {
            // lea rbx, [start], then lea rax, [end], then cmp rbx, rax.
            let place = text.offset + i
            if file.read!{u32}(place) & 0xFF_FFFF != 0x1D_8D48 or
               file.read!{u32}(place + 7) & 0xFF_FFFF != 0x05_8D48 or
               file.read!{u32}(place + 14) & 0xFF_FFFF != 0xC3_3948
            {
                continue
            }

            let end = text.address + i + 14 + file.read!{u32}(place + 10)
            var at  = text.address + i + 7 + file.read!{u32}(place + 3)
            var list: Array!{u64}
            while at < end
            {
                list.add(file.read!{u64}(file.offsetOf(at)) - ImageBase)
                at += 8
            }

            result.add(#move list)
        }
    }

    return result
}

// An object gives its start and its end to what holds it, and a program calls those of each object once.
#test
{
    const Started = """

        #global public
        var total = 5

        #init { total = 42 }
        #drop { Swag.print("dropped\\n") }

        #[Swag.CallingConvention(.C)]
        func count%()->s32 => total

        """

    const Holder = """

        #[Swag.Foreign("a", link: "one.%", callconv: .C)]
        func count1()->s32
        #[Swag.Foreign("b", link: "two.%", callconv: .C)]
        func count2()->s32

        #main { Swag.print(count1() + count2()) }

        """

    var work: DriverWorkspace
    work.add("one.swg", Format.toString(Started, 1))
    work.add("two.swg", Format.toString(Started, 2))
    for extension, i in ["lib", "obj"]
    {
        work.add("use.swg", Format.toString(Holder, extension, extension))
        for configuration in ["devmode", "release"]
        {
            for name in ["one", "two"]
            {
                work.require(Format.toString("build -f %.swg --os windows -ak % -bc % -od . -s", name, i ? "object" : "static-library", configuration), "exit 0\n")
            }

            if i
            {
                let bytes  = readFile(ref work, "one.obj")
                let object = PeReader.openObject(bytes.toSlice())
                for name in [".CRT$XCU", ".CRT$XTU"]
                {
                    let section = object.section(name)
                    Swag.require(section.flags == 0x4040_0040 and
                                 section.fileSize == 8 and
                                 section.fieldCount == 1)
                    Swag.require(object.read!{u32}(section.fields) == 0 and object.read!{u32}(section.fields + 4) == 0)
                    Swag.require(object.read!{u16}(section.fields + 8) == 1)     // The whole address
                    Swag.require(object.read!{u64}(section.offset) < object.section(".text").fileSize)
                }
            }

            work.require(Format.toString("build -f use.swg --os windows -bc % -od out -s", configuration), "exit 0\n")
            let bytes = readFile(ref work, "out/use.exe")
            let file  = PeReader.openImage(bytes.toSlice())
            let lists = listCalled(ref file)
            var known: Array!{u64}
            Swag.require(lists.count == 2, Format.toString("% lists", lists.count))
            for ref list in lists
            {
                Swag.require(list.count == 2, Format.toString("% functions", list.count))
                for function in list
                {
                    Swag.require(file.sections[sectionAt(ref file, function)].flags & 0x20 != 0)
                    Swag.require(Slice.findLinear(known.toSlice(), function) == Swag.U64.Max)
                    known.add(function)
                }
            }

            if #os == Swag.TargetOs.Windows
            {
                work.require(Format.toString("run -f use.swg -bc % -od out -s", configuration), "84dropped\ndropped\nexit 0\n")
            }
        }
    }
}
