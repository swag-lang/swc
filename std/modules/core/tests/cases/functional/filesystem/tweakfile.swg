#global #[Swag.StrictSafety]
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

    requireError(try tweak.parse("/TweakCycle\nfoo $bar\nbar $foo\n"), Errors.SyntaxError)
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

    requireError(try tweak.parse("/TweakSelfCycle\nvalue $value\n"), Errors.SyntaxError)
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

    requireError(try tweak.parse("/TweakLoop\nfirst $second\nsecond $third\nthird $second\n"), Errors.SyntaxError)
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

struct TweakTexts
{
    title:   string = "Title"
    caption: string = "Caption"
    owned:   String
    count:   s32
}

// A text owns the rest of its line, '#' included, while a quoted one keeps its blanks, decodes
// escapes and may carry a comment. A `string` field outlives the content it was read from.
#test
{
    var texts: TweakTexts
    var tweak: File.TweakFile
    tweak.registerFolder(ref texts)

    var content = String.from("title  50 % #1 of the list\ncaption \"  Tab\\tNext\"   # a comment\nowned Raw \\n \"text\"\ncount 3 # a comment\n")
    discard expect tweak.parse(content.toString())
    #[Swag.Trusted("The address and the length are those of the string, which nothing reads after")]
    {
        Memory.set(unwrap content.buffer, '?', content.length)
    }

    Swag.require(texts.title == "50 % #1 of the list")
    Swag.require(texts.caption == "  Tab\tNext")
    Swag.require(texts.owned == "Raw \\n \"text\"")
    Swag.require(texts.count == 3)
}

// A text can be copied with '$', and every assigned value is recorded once by address.
#test
{
    var texts: TweakTexts
    var tweak: File.TweakFile
    tweak.registerFolder(ref texts)

    discard expect tweak.parse("title Bonjour\ncaption $title\ntitle Salut\n")
    Swag.require(texts.title == "Salut")
    Swag.require(texts.caption == "Salut")

    Swag.require(tweak.assigned.count == 2)
    Swag.require(tweak.assigned.contains(ref texts.title))
    Swag.require(tweak.assigned.contains(ref texts.caption))
}

// A quoted text must be closed and followed by nothing but a comment.
#test
{
    let cases: [2] string = ["\ntitle \"open\n", "\ntitle \"closed\" tail\n"]
    for source in cases
    {
        var texts: TweakTexts
        var tweak: File.TweakFile
        tweak.registerFolder(ref texts)

        var errorOutcome: Swag.Error
        discard catch tweak.parse(source) into errorOutcome
        let error = errorOutcome.value()
        Swag.require(error is Errors.SyntaxError)
        Swag.require(assume cast(*const Errors.SyntaxError, error).line == 2)
        Swag.require(texts.title == "Title")
    }
}

// The fields come in any order, more than once, and from several folders.
#test
{
    var alpha: TweakAlpha
    var beta:  TweakBeta
    var tweak: File.TweakFile
    tweak.registerFolder(ref alpha)
    tweak.registerFolder(ref beta)
    discard expect tweak.parse("/TweakAlpha\nbar 1\nfoo 2\nfoo 3\nbar 4\n/TweakBeta\nfoo 5\n/TweakAlpha\nfoo 6\n/TweakBeta\nbar 7\n")
    Swag.require(alpha.foo == 6 and alpha.bar == 4)
    Swag.require(beta.foo == 5 and beta.bar == 7)
    Swag.require(tweak.assigned.count == 4)

    requireError(try tweak.parse("/TweakAlpha\nfoo 1\nfooo 2\n"), Errors.SyntaxError)
}

namespace TweakScope
{
    struct Named
    {
        value: s32
        text:  String
        list:  Array!{s32}
    }
}

// A folder line names its struct with or without its namespace, and nothing else follows it.
#test
{
    var folder: TweakScope.Named
    var tweak:  File.TweakFile
    tweak.registerFolder(ref folder)
    for text in ["/Named\nvalue 1", "/TweakScope.Named\nvalue 2", "/Named # note\nvalue 3"]
    {
        expect tweak.parse(text)
    }

    Swag.require(folder.value == 3)
    requireError(try tweak.parse("/Named extra\n"), Errors.SyntaxError)
    requireError(try tweak.parse("/Other.Named\n"), Errors.SyntaxError)
    requireError(try tweak.parse("/Scope.Named\n"), Errors.SyntaxError)
}

// A name does not reach the storage of a text or of an array.
#test
{
    var folder: TweakScope.Named
    folder.text = "kept"
    folder.list.add([1, 2])
    var tweak: File.TweakFile
    tweak.registerFolder(ref folder)
    for text in ["text.length 100", "text.capacity 5", "list.count 100", "value.other 1"]
    {
        requireError(try tweak.parse(text), Errors.SyntaxError)
    }

    Swag.require(folder.text == "kept" and folder.list.count == 2)
}
