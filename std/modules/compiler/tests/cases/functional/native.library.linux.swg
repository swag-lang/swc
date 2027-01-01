#global if #os == Swag.TargetOs.Linux
#global private
#global #[Swag.StrictSafety]

using Core

#[Swag.CallingConvention(.C)]
{
    alias Count  = func(s32)->s32
    alias Scale  = func(f64, f32)->f64
    alias Letter = func(s32, u8)->u8
}

const Source = """

    const Names: [3] string = ["one", "two", "three"]
    var total = 5
    #init { total *= 20 }
    #drop { total = 0 }
    namespace Lib
    {
    func count(x: s32)->s32 { total += x
        return total }
    func scale(x: f64, y: f32)->f64 => x * y
    func letter(index: s32, at: u8)->u8 => Names[index][at]
    }

    """

// This process loads a library, and calls its functions with the C convention.
#test
{
    let parsed    = ParsedSources.from([Source])
    let exports   = [FunctionExport{"Lib.count"}, FunctionExport{"Lib.scale", "lib_scale"}, FunctionExport{"Lib.letter"}]
    let directory = ElfDirectory.create()
    for level, i in [OptimizationLevel.None, OptimizationLevel.Full]
    {
        let program = expect compileProgram(parsed.sources.toSlice(), {level: level, exports: exports, native: {output: .SharedLibrary}})
        Swag.require(program.errorCount == 0)
        let file    = directory.add(i ? "full.so" : "none.so", program.bytes.toSlice())
        var library = expect NativeLibrary.load(file.toString())
        var count: Count
        #[Swag.Trusted("the compiled export count has the Count signature and C calling convention")]
        {
            count = cast(Count, unwrap library.symbol("count"))
        }
        var scale: Scale
        #[Swag.Trusted("the compiled export lib_scale has the Scale signature and C calling convention")]
        {
            scale = cast(Scale, unwrap library.symbol("lib_scale"))
        }
        var letter: Letter
        #[Swag.Trusted("the compiled export letter has the Letter signature and C calling convention")]
        {
            letter = cast(Letter, unwrap library.symbol("letter"))
        }
        Swag.require(count(1) == 101 and count(-2) == 99)
        Swag.require(scale(1.25, 3) == 3.75)
        Swag.require(letter(2, 1) == 'h')
        Swag.require(library.symbol("Lib.scale") == null and library.symbol("scale") == null)
        library.close()
    }
}

// An export names a function of the sources.
#test
{
    let parsed  = ParsedSources.from([Source])
    let exports = [FunctionExport{"count"}]
    discard catch compileProgram(parsed.sources.toSlice(), {exports: exports, native: {output: .SharedLibrary}}) as e
    {
        requireRefusal(e, "no function has the name `count` of an export")
        return
    }

    Swag.require(false)
}
