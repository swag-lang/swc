#global private

using Core

// The same functions under the names of each system.
const Library = #os == Swag.TargetOs.Windows ? "ucrtbase" : "libc.so.6"
const Pid     = #os == Swag.TargetOs.Windows ? "_getpid" : "getpid"

const Declarations = """

    #[Swag.CallingConvention(.C)]
    alias Compare = func(*const void, *const void)->s32
    #[Swag.Foreign("%", callconv: .C)]
    {
    #[Swag.ConstExpr]
    func abs(value: s32)->s32
    func qsort(base: *void, count, size: u64, compare: Compare)
    func malloc(size: u64)->*void
    func missingOne()->s32
    }
    #[Swag.Foreign("%", "%", callconv: .C)]
    func pid()->s32
    #[Swag.Foreign("swag_no_library", callconv: .C)]
    func far()->s32
    #[Swag.CallingConvention(.C)]
    func backwards(a, b: *const void)->s32 => deref cast(*const s32, b) - deref cast(*const s32, a)
    func sorted()->[4] s32
    {
    var values: [4] s32 = [4, 1, 3, 2]
    qsort(ref values[0], 4, 4, ref backwards)
    return values
    }

    """

func withForeign(source: string)->String
{
    var result = Format.toString(Declarations, Library, Library, Pid)
    result.append(source)
    return result
}

// Returns the first message of a program, with its name.
func messageOf(source: string)->String
{
    let file = SourceFile.fromText("test.swg", source)
    var unit: SyntaxUnit
    unit.parse(ref file)
    discard lowerSources([LoweringSource{ref file, ref unit}])
    return unit.diagnostics.items.isEmpty()
           ? {}
           : Format.toString("%: %", unit.diagnostics.items[0].id.name(), unit.diagnostics.items[0].message)
}

// What runs at compile time can call the system, which can call it back.
#test
{
    expectOutput(withForeign("""
        const A = abs(-7)
        const B = #run abs(-9) + 1
        const C = #run sorted()
        const D = #run pid()
        #main { Swag.print(A, " ", B, " ", C[0], C[1], C[2], C[3], " ", D > 0) }
        """),
                 "7 10 4321 true",
                 callsAddresses: true)
}

// The result keeps what leads to the program, and copies what the evaluation allocated.
#test
{
    expectOutput(withForeign("""
        var g_Value = 5
        func choose()->Compare { return pid() > 0 ? ref backwards : ref backwards }
        func place()->*s32 { discard pid()
            return ref g_Value }
        const F = #run choose()
        const P = #run place()
        #main
        {
        var a = 1_s32
        var b = 3_s32
        Swag.print(F(ref a, ref b), " ", deref P)
        }
        """),
                 "2 5",
                 callsAddresses: true)
}

// Why an evaluation stops is reported as it is without the system.
#test
{
    const Cases = [
        ["const A = pid()", "sema_err_expr_not_const"],
        ["const A = #run missingOne()", "has no function 'missingOne'"],
        ["const A = #run far()", "the library 'swag_no_library' of the function 'far' cannot be loaded"],
        ["func f(x: s32)->s32 { let p = pid()\n    return p / (x + p - p) }\nconst A = #run f(0)", "division by zero"],
        ["func f(x: s32)->s32 => f(x + 1) + pid()\nconst A = #run f(1)", "its calls nest too deeply"],
        ["func f()->s32 { discard pid()\n    Swag.panic(\"told\", #curlocation) }\nconst A = #run f()", "told"],
        ["func f()->*s32 { discard pid()\n    var x = 1_s32\n    return cast(*s32, cast(u64, ref x)) }\nconst A = #run f()", "sema_err_constant_storage_not_static"]]
    for item in Cases
    {
        let message = messageOf(withForeign(String.join(item[0], "\n#main {}")))
        Swag.require(Utf8.contains(cast([..] const u8, message), item[1]), message)
    }
}

// Machine code does not have the functions that only the data leads to: one that calls them starts again with all of
// them, and one that keeps their address gives the one of the program.
#test
{
    expectOutput(withForeign("""
        interface IShape { mtd area()->s32, mtd double()->s32, }
        struct Square { side: s32 }
        impl IShape for Square { mtd impl area()->s32 => .side * .side
        mtd impl double()->s32 => .area() * 2 }
        func three()->s32 => 3
        func four()->s32 => 4
        #[Swag.CallingConvention(.C)]
        func upwards(a, b: *const void)->s32 => deref cast(*const s32, a) - deref cast(*const s32, b)
        struct Pick { get: func()->s32
        order: Compare }
        const Picks: [2] Pick = [{ref three, ref backwards}, {ref four, ref upwards}]
        func area(shape: IShape)->s32 { discard pid()
            return shape.area() + shape.double() }
        func pick(i: u64)->Pick { discard pid()
            return Picks[i] }
        func call(i: u64)->s32 { discard pid()
            return Picks[i].get() }
        func sortedBy(i: u64)->[3] s32
        {
        var values: [3] s32 = [2, 3, 1]
        qsort(ref values[0], 3, 4, Picks[i].order)
        return values
        }
        const Area = #run { var a = Square{3}
            return area(a) }
        const Kept = #run pick(1)
        const Called = #run call(1) + call(0)
        const Down = #run sortedBy(0)
        const Up = #run sortedBy(1)
        #main { Swag.print(Area, " ", Kept.get(), " ", Called, " ", Down[0], Down[1], Down[2], " ", Up[0], Up[1], Up[2]) }
        """),
                 "27 4 7 321 123",
                 callsAddresses: true)
}
