#global private

using Core

struct Small { a, b, c: u8 }
struct Point { x, y: f32 }
struct Real { value: f64 }
struct Pair { a, b: s64 }
struct Large { a, b, c: s32, d: f64 }

// Functions with the convention of Windows, whatever the system. A structure of 1, 2, 4 or 8 bytes is in an integer
// register, and any other one is in memory.
#[Swag.CallingConvention(.WindowsX64)]
{
    func small(k: s32, v: Small)->s32 => cast(s32, v.a) * 100 + cast(s32, v.b) * 10 + cast(s32, v.c) + k * 1000
    func makeSmall(k: s32)->Small => {cast(u8, k), cast(u8, k + 1), cast(u8, k + 2)}
    func point(v: Point, k: f32, w: Point)->Point => {v.x * k + w.x, v.y * k + w.y}
    func real(a: f64, v: Real)->Real => {a * v.value}
    func pair(v: Pair, k: s64)->Pair => {v.b + k, v.a - k}

    func large(a, b: s8, v: Large, c: u16, d: Point, e: Large)->Large
    {
        return {v.a + cast(s32, a), v.b + cast(s32, b), v.c + cast(s32, c) + e.c, v.d + cast(f64, d.x) + e.d}
    }
}

const Program = """

    struct Small { a, b, c: u8 }
    struct Point { x, y: f32 }
    struct Real { value: f64 }
    struct Pair { a, b: s64 }
    struct Large { a, b, c: s32, d: f64 }

    #[Swag.CallingConvention(.WindowsX64)]
    {
    alias SmallCall = func(s32, Small)->s32
    alias SmallMake = func(s32)->Small
    alias PointCall = func(Point, f32, Point)->Point
    alias RealCall  = func(f64, Real)->Real
    alias PairCall  = func(Pair, s64)->Pair
    alias LargeCall = func(s8, s8, Large, u16, Point, Large)->Large
    }

    func address(value: u64)->*const void => cast(*const void, value)

    #main
    {
    let made = cast(SmallMake, address(AT_makeSmall))(7)
    Swag.print(made.a, made.b, made.c, " ", cast(SmallCall, address(AT_small))(4, {1, 2, 3}), " ")
    let p = cast(PointCall, address(AT_point))({1.5, 2}, 2, {0.5, 1})
    Swag.print(cast(f64, p.x), ",", cast(f64, p.y), " ", cast(RealCall, address(AT_real))(1.5, {5}).value, " ")
    var q = cast(PairCall, address(AT_pair))({3, 10}, 2)
    q = cast(PairCall, address(AT_pair))(q, 100)
    Swag.print(q.a, ",", q.b, " ")
    let v = Large{1, 2, 3, 4.5}
    let w = cast(LargeCall, address(AT_large))(-1, 2, v, 65535, {0.25, 9}, {5, 6, 7, 1})
    Swag.print(w.a, ",", w.b, ",", w.c, ",", w.d, " ", v.a, v.b, v.c)
    }

    """

#test
{
    var text = String.from(Program)
    text.replace("AT_makeSmall", address(cast(*const void, ref makeSmall)))
    text.replace("AT_small", address(cast(*const void, ref small)))
    text.replace("AT_point", address(cast(*const void, ref point)))
    text.replace("AT_real", address(cast(*const void, ref real)))
    text.replace("AT_pair", address(cast(*const void, ref pair)))
    text.replace("AT_large", address(cast(*const void, ref large)))
    expectOutput(text, "789 4123 3.50000000,5.0 7.50000000 101,-88 0,4,65545,5.75000000 123", callsAddresses: true)
}

func address(value: *const void)->String => Format.toString("%_u64", cast(u64, value))

// A program for Windows gives to C functions that take one register for each structure, with the address of a large one
// that they return as the first parameter.
#test
{
    let source =
        """
            struct Two { x, y: s32 }
            struct Big { a, b, c: s64 }
            #[Swag.CallingConvention(.C)]
            {
                func area(k: s32, p: Two, t: string)->Two => {k, p.y + cast(s32, t.count)}
                func large(x: Big)->Big => x
            }
            #main { var a = ref area
                var b = ref large
                discard a
                discard b }
            """
    let file = SourceFile.fromText("test.swg", source)
    var unit: SyntaxUnit
    unit.parse(ref file)
    let program = lowerSources([LoweringSource{ref file, ref unit}], {system: .Windows})
    Swag.require(program.errorCount == 0, program.errorCount == 0 ? "" : unit.diagnostics.items[0].message.toString())
    var found: String
    for ref item in program.module.functions where item.name == "area.entry" or item.name == "large.entry"
    {
        found.appendFormat("% % %;", item.name, item.paramCount, item.returnType)
    }

    Swag.require(found == "area.entry 3 IrType.I64;large.entry 2 IrType.I64;", found.toString())
}
