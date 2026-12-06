#global if #command == Swag.CompilerCommand.Test
#global private

using Swag

struct TweakAlpha
{
    foo: s32
    bar: s32
}

struct TweakBeta
{
    bar: s32
    foo: s32
}

#test
{
    var alpha: TweakAlpha
    var beta:  TweakBeta
    var tweak: File.TweakFile

    tweak.registerFolder!{TweakAlpha}(ref alpha)
    tweak.registerFolder!{TweakBeta}(ref beta)

    discard expect tweak.parse("/TweakAlpha\nfoo 1\nbar $foo\n/TweakBeta\nbar 2\nfoo $bar\n")
    Swag.require(alpha.foo == 1)
    Swag.require(alpha.bar == 1)
    Swag.require(beta.bar == 2)
    Swag.require(beta.foo == 2)
}

#test
{
    struct TweakCycle
    {
        foo: s32
        bar: s32
    }

    var cycle: TweakCycle
    var tweak: File.TweakFile

    tweak.registerFolder!{TweakCycle}(ref cycle)

    var err2Outcome: Swag.Error
    discard catch tweak.parse("/TweakCycle\nfoo $bar\nbar $foo\n") into err2Outcome
    let err2 = err2Outcome.value()
    Swag.require(err2 != null)
    Swag.require(err2 is Errors.SyntaxError)
}

// A reference to its own field is a cycle just like a multi-field reference loop.
#test
{
    struct TweakSelfCycle
    {
        value: s32
    }

    var value: TweakSelfCycle
    var tweak: File.TweakFile
    tweak.registerFolder(ref value)

    var errorOutcome: Swag.Error
    discard catch tweak.parse("/TweakSelfCycle\nvalue $value\n") into errorOutcome
    Swag.require(errorOutcome.value() is Errors.SyntaxError)
    Swag.require(value.value == 0)
}

// A reference cycle that does not pass through the first reference is reported too.
#test
{
    struct TweakLoop
    {
        first:  s32
        second: s32
        third:  s32
    }

    var loop:  TweakLoop
    var tweak: File.TweakFile
    tweak.registerFolder!{TweakLoop}(ref loop)

    var errOutcome: Swag.Error
    discard catch tweak.parse("/TweakLoop\nfirst $second\nsecond $third\nthird $second\n") into errOutcome
    let err = errOutcome.value()
    Swag.require(err is Errors.SyntaxError)
}

namespace TweakDeep
{
    public struct Sheet
    {
        public
        {
            width:  f32 = 1
            height: f32 = 2
        }
    }

    public struct Palette
    {
        public main: s32
    }
}

// A folder line names the struct without its namespace, and floats parse from integers.
#test
{
    var sheet:   TweakDeep.Sheet
    var palette: TweakDeep.Palette
    var tweak:   File.TweakFile

    tweak.registerFolder!{TweakDeep.Sheet}(ref sheet)
    tweak.registerFolder!{TweakDeep.Palette}(ref palette)

    discard expect tweak.parse("/Sheet\nwidth 44\nheight 27.5\n/Palette\nmain 3\n")
    Swag.require(sheet.width == 44)
    Swag.require(sheet.height == 27.5)
    Swag.require(palette.main == 3)
}

// Captured parser failures retain the domain message and one-based input line.
#test
{
    struct InvalidLine
    {
        source:  string
        message: string
    }

    let cases: [4] InvalidLine = [
        InvalidLine{"\n/\n", "invalid folder name"},
        InvalidLine{"\n@\n", "invalid value name"},
        InvalidLine{"\nfoo $\n", "invalid reference name"},
        InvalidLine{"\n/Missing\n", "unknown folder [[Missing]]"}]

    for invalid in cases
    {
        var alpha: TweakAlpha
        var tweak: File.TweakFile
        tweak.registerFolder(ref alpha)

        var errorOutcome: Swag.Error
        discard catch tweak.parse(invalid.source) into errorOutcome
        let error = errorOutcome.value()
        Swag.require(error is Errors.SyntaxError)
        Swag.require(Errors.message(error) == invalid.message)
        let syntax = assume cast(*const Errors.SyntaxError, error)
        Swag.require(syntax.line == 2)
        Swag.require(alpha.foo == 0 and alpha.bar == 0)
    }
}

// An unknown folder after a known one is reported on its own line; it neither keeps the earlier
// selection nor undoes the assignments made under it.
#test
{
    var alpha: TweakAlpha
    var beta:  TweakBeta
    var tweak: File.TweakFile
    tweak.registerFolder(ref alpha)
    tweak.registerFolder(ref beta)

    var errorOutcome: Swag.Error
    discard catch tweak.parse("/TweakAlpha\nfoo 1\n/Missing\nbar 2\n") into errorOutcome
    let error = errorOutcome.value()
    Swag.require(error is Errors.SyntaxError)
    Swag.require(Errors.message(error) == "unknown folder [[Missing]]")
    let syntax = assume cast(*const Errors.SyntaxError, error)
    Swag.require(syntax.line == 3)
    Swag.require(alpha.foo == 1 and alpha.bar == 0)
    Swag.require(beta.foo == 0 and beta.bar == 0)
}
