#global if #os == Swag.TargetOs.Linux
#global private

using Core

private const Source = """

    struct Block!{N: u64} { bytes: [N] u8 }

    #[Swag.NoInline]
    func same(a, b: string)->bool => a == b

    // Values that stay on the stack over the comparison.
    #[Swag.NoInline]
    func sameAround(a, b: string, seed: s32)->s32
    {
    var kept: [16] s32
    for i in 16 { kept[i] = seed * cast(s32, i) }
    let isSame = a == b
    return kept[seed & 15] + kept[15] + (isSame ? 1000 : 0)
    }

    #[Swag.NoInline]
    func copy!{N: u64}(into, from: *Block!{N}) { deref into = deref from }

    #[Swag.NoInline]
    func clear!{N: u64}(into: *Block!{N}) { deref into = {} }

    #[Swag.NoInline]
    func checkMoves!{N: u64}()
    {
    var bytes: [3] Block!{N}
    for i in N { bytes[0].bytes[i] = 0xEE
        bytes[1].bytes[i] = cast(u8, i & 0x7F)
        bytes[2].bytes[i] = 0xEE }
    var target: [3] Block!{N}
    for ref it in target { copy(it, ref bytes[0]) }
    copy(ref target[1], ref bytes[1])
    var wrong = 0
    for i in N { wrong += target[0].bytes[i] == 0xEE and target[1].bytes[i] == i & 0x7F and target[2].bytes[i] == 0xEE ? 0 : 1 }
    clear(ref target[1])
    for i in N { wrong += target[0].bytes[i] == 0xEE and target[1].bytes[i] == 0 and target[2].bytes[i] == 0xEE ? 0 : 1 }
    Swag.print(N, ":", wrong, " ")
    }

    #test
    {
    var left, right: [320] u8
    for i in 320 { left[i] = cast(u8, i & 0x7F)
        right[i] = left[i] }
    var wrong = 0
    for size in 0_u64 to 300
    {
    let a = Swag.makeString(ref left[3], size)
    let b = Swag.makeString(ref right[3], size)
    right[2] = 0xFF
    right[3 + size] = 0xFF
    wrong += same(a, b) ? 0 : 1
    wrong += sameAround(a, b, cast(s32, size)) == cast(s32, size * (size & 15) + size * 15 + 1000) ? 0 : 1
    right[3 + size] = left[3 + size]
    for at in size
    {
    right[3 + at] ^= 0x80
    wrong += same(a, b) ? 1 : 0
    right[3 + at] ^= 0x80
    }
    }

    Swag.print("equal ", wrong, " moves ")
    checkMoves!{193}()
    checkMoves!{255}()
    checkMoves!{256}()
    checkMoves!{257}()
    checkMoves!{1000}()
    checkMoves!{2047}()
    checkMoves!{2048}()
    checkMoves!{2049}()
    Swag.print("\\n")
    }

    #test
    {
    var block: Block!{500}
    let first = Swag.catchPanic(func||()
    {
    let name = Swag.makeString(cast([*] const u8, 0x7000_0000_0000_u64), 40)
    discard same(name, name)
    Swag.print(same(name, "1234567890123456789012345678901234567890"))
    })
    Swag.print(first.raised, " ", first.loc.lineStart, "\\n")
    let second = Swag.catchPanic(func|ref block|() { copy(ref block, cast(*Block!{500}, 0x7000_0000_0000_u64)) })
    Swag.print(second.raised, " ", second.loc.lineStart, "\\n")
    }

    """

// Native functions share the code that compares, copies and clears many bytes, and the JIT writes it in place. Both do
// the same for every size, next to values on the stack, and a bad address there has the place of the operation.
#test
{
    const Wanted = "equal 0 moves 193:0 255:0 256:0 257:0 1000:0 2047:0 2048:0 2049:0"

    var work: DriverWorkspace
    work.add("f.swg", Source)
    for engine in ["jit", "native"]
    {
        for configuration in ["devmode", "release"]
        {
            let actual = work.run(Format.toString("test -f f.swg -od out --engine % -bc %", engine, configuration))
            let bytes  = cast([..] const u8, actual)
            Swag.require(Utf8.contains(bytes, Wanted), actual.toString())
            Swag.require(Utf8.contains(bytes, "true 5\n") and Utf8.contains(bytes, "true 18\n"), actual.toString())
        }
    }
}
