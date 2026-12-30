#global #[Swag.StrictSafety]
#global private

using Swag

enum ParseMode
{
    Alpha
    Beta
    Gamma
}

struct BasicOptions
{
    #[CommandLine.ArgParams(nameAlias: "n")]
    delta:   s32
    count:   s32
    enabled: bool
    mode:    ParseMode
}

struct AdvancedOptions
{
    #[CommandLine.ArgParams(nameAlias: "n")]
    name:      String
    enabled:   bool
    threshold: f32
    values:    Array!{s32}
    labels:    Array!{String}
}

struct NameOptions
{
    #[CommandLine.ArgParams(nameAlias: "n")]
    name: String
}

struct NumericOptions
{
    enabled:   bool
    threshold: f32
}

struct ArrayOptions
{
    values: Array!{s32}
    labels: Array!{String}
}

struct UnsupportedValue
{
    x: s32
}

struct UnsupportedOptions
{
    point: UnsupportedValue
}

func parseFailed(args: [..] const string)->bool
{
    var options:    BasicOptions
    var errOutcome: Swag.Error
    discard catch CommandLine.parse(ref options, args) into errOutcome
    let err = errOutcome.value()
    return err != null
}

func parseAdvancedFailed(args: [..] const string)->bool
{
    var options:     AdvancedOptions
    var err2Outcome: Swag.Error
    discard catch CommandLine.parse(ref options, args) into err2Outcome
    let err2 = err2Outcome.value()
    return err2 != null
}

func assertStringValues(values: Array!{String}, expected: [..] const string)->bool
{
    if values.count != expected.count
    {
        return false
    }

    for i in values.count
    {
        if values[i] != expected[i]
        {
            return false
        }
    }

    return true
}

#test
{
    let args: [4] string = ["  -name:Bob  ", " -count = 42 ", "", "payload"]
    let split = CommandLine.splitArguments(args, {})

    Swag.require(split.count == 5)
    Swag.require(split[0] == "-name")
    Swag.require(split[1] == "Bob")
    Swag.require(split[2] == "-count")
    Swag.require(split[3] == "42")
    Swag.require(split[4] == "payload")
}

#test
{
    let args: [4] string = [" -threshold = -.5 ", "-values:-1", " 2 ", " 3 "]
    let split = CommandLine.splitArguments(args, {})

    Swag.require(split.count == 6)
    Swag.require(split[0] == "-threshold")
    Swag.require(split[1] == "-.5")
    Swag.require(split[2] == "-values")
    Swag.require(split[3] == "-1")
    Swag.require(split[4] == "2")
    Swag.require(split[5] == "3")
}

#test
{
    var options = BasicOptions{}
    let args: [7] string = ["-delta", "-7", "-count", "-12", "-enabled", "-mode", "Gamma"]

    let result = expect CommandLine.parse(ref options, args)

    Swag.require(options.delta == -7)
    Swag.require(options.count == -12)
    Swag.require(options.enabled)
    Swag.require(options.mode == .Gamma)

    Swag.require(result.isSet(ref options.delta))
    Swag.require(result.isSet(ref options.count))
    Swag.require(result.isSet(ref options.enabled))
    Swag.require(result.isSet(ref options.mode))
}

#test
{
    let fieldByName  = CommandLine.getField(#typeof(NameOptions), "name")
    let fieldByAlias = CommandLine.getField(#typeof(NameOptions), "n")
    let missing      = CommandLine.getField(#typeof(NameOptions), "missing")

    Swag.require(fieldByName.field != null)
    Swag.require(fieldByAlias.field != null)
    Swag.require(fieldByName.index == 0)
    Swag.require(fieldByAlias.index == 0)
    Swag.require(missing.field == null)
    Swag.require(missing.index == Swag.U64.Max)
}

#test
{
    Swag.require(CommandLine.isSameName("buildCfg", "BUILD-CFG"))
    Swag.require(CommandLine.isSameName("build_cfg", "build-cfg"))
    Swag.require(not CommandLine.isSameName("buildCfg", "build-flag"))
}

#test
{
    Swag.require(CommandLine.isOption("-count", {}))
    Swag.require(not CommandLine.isOption("count", {}))
    Swag.require(not CommandLine.isOption("", {}))

    Swag.require(CommandLine.isValue("-12", #typeof(s32), {}))
    Swag.require(CommandLine.isValue("-.5", #typeof(f32), {}))
    Swag.require(not CommandLine.isValue("-", #typeof(s32), {}))
    Swag.require(not CommandLine.isValue("-.", #typeof(f32), {}))
    Swag.require(not CommandLine.isValue("-option", #typeof(string), {}))
    Swag.require(CommandLine.isValue("value", #typeof(string), {}))
}

#test
{
    var options: NameOptions
    let result = expect CommandLine.parse(ref options, ["-n:Alice"])
    Swag.require(options.name == "Alice")
    Swag.require(result.isSet(ref options.name))
}

#test
{
    var options: ArrayOptions
    let path   = "C:\\Users\\Alice\\temp\\file.txt"
    let result = expect CommandLine.parse(ref options, ["-labels", path, "Alice"])
    Swag.require(assertStringValues(options.labels, [path, "Alice"]))
    Swag.require(result.isSet(ref options.labels))
}

#test
{
    var options: NameOptions
    let result = expect CommandLine.parse(ref options, ["-n:-Alice"])
    Swag.require(options.name == "-Alice")
    Swag.require(result.isSet(ref options.name))
}

// Unquoted strings are literal command-line values, including Windows path separators.
#test
{
    var options: NameOptions
    let path   = "C:\\Users\\Alice\\temp\\file.txt"
    let result = expect CommandLine.parse(ref options, [Format.toString("--name=%", path)])
    Swag.require(options.name == path)
    Swag.require(result.isSet(ref options.name))
}

#test
{
    var options: NameOptions
    let result = expect CommandLine.parse(ref options, ["-n=", "Alice"], {captureUnknown: true})
    let split  = CommandLine.splitArguments(["-n="], {})

    Swag.require(options.name.isEmpty())
    Swag.require(result.isSet(ref options.name))
    Swag.require(result.unknown.count == 1 and result.unknown[0] == "Alice")
    Swag.require(split.count == 1 and split[0] == "-n")
    Swag.require(parseFailed(["-count=", "42"]))
}

#test
{
    var options: NumericOptions
    let result = expect CommandLine.parse(ref options, ["-enabled", "false"])
    Swag.require(not options.enabled)
    Swag.require(result.isSet(ref options.enabled))
    Swag.require(not result.isSet(ref options.threshold))
}

#test
{
    var value = 0_f32
    var rest: string
    #[Swag.Trusted("Each address shows a value of the type that the description with it states")]
    {
        rest = expect StrConv.parseValue(ref value, f32, "-0.5")
    }

    Swag.require(rest.count == 0)
    Swag.require(value == -0.5)
}

#test
{
    var options: NumericOptions
    let result = expect CommandLine.parse(ref options, ["-threshold", "-0.5"])
    Swag.require(options.threshold == -0.5)
    Swag.require(result.isSet(ref options.threshold))
    Swag.require(not result.isSet(ref options.enabled))
}

#test
{
    var options: ArrayOptions
    let result = expect CommandLine.parse(ref options, ["-values:-1", "2", "3"])
    Swag.require(Slice.equals(options.values.toSlice(), [-1, 2, 3]))
    Swag.require(not result.isSet(ref options.labels))
    Swag.require(result.isSet(ref options.values))
}

#test
{
    var options: ArrayOptions
    let result = expect CommandLine.parse(ref options, ["-labels", "Bob Smith", "Alice"])
    Swag.require(assertStringValues(options.labels, ["Bob Smith", "Alice"]))
    Swag.require(not result.isSet(ref options.values))
    Swag.require(result.isSet(ref options.labels))
}

#test
{
    var options: ArrayOptions
    let result = expect CommandLine.parse(ref options, ["-labels:-Bob", "Alice"])
    Swag.require(assertStringValues(options.labels, ["-Bob", "Alice"]))
    Swag.require(not result.isSet(ref options.values))
    Swag.require(result.isSet(ref options.labels))
}

#test
{
    Swag.require(parseFailed(["-missing", "42"]))
    Swag.require(parseFailed(["-count"]))
    Swag.require(parseFailed(["-count", "nope"]))
    Swag.require(parseFailed(["stray-positional"]))
    Swag.require(parseAdvancedFailed(["-labels"]))
    Swag.require(parseAdvancedFailed(["-values"]))
    Swag.require(parseAdvancedFailed(["-threshold", "-"]))
}

// Fields outside the supported scalar and dynamic-array types fail with a format error.
#test
{
    var options: UnsupportedOptions
    requireError(try CommandLine.parse(ref options, ["-point", "0,0"]), Errors.UnsupportedFormatError)
}

// A double dash, a different case, and the '-'/'_' separators all reach the same field.
#test
{
    var options: BasicOptions
    let result = expect CommandLine.parse(ref options, ["--delta", "-7", "-Count", "-12", "--e-na_bled"])

    Swag.require(options.delta == -7)
    Swag.require(options.count == -12)
    Swag.require(options.enabled)
    Swag.require(result.isSet(ref options.delta) and
                 result.isSet(ref options.count) and
                 result.isSet(ref options.enabled))
}

// The leading non-option tokens become positionals when asked for, and parsing goes on.
#test
{
    var options: BasicOptions
    let result = expect CommandLine.parse(ref options, ["run", "snake", "-count", "3"], {capturePositionals: true})

    Swag.require(result.positionals.count == 2)
    Swag.require(result.positionals[0] == "run")
    Swag.require(result.positionals[1] == "snake")
    Swag.require(options.count == 3)
    Swag.require(result.unknown.isEmpty())
}

// What names no field is captured verbatim and in order, values included, so a caller can
// forward it to another program.
#test
{
    var options: BasicOptions
    let result = expect CommandLine.parse(ref options, ["--seed", "123", "-count", "3", "--rebuild", "--out:dir with space"], {captureUnknown: true})

    Swag.require(options.count == 3)
    Swag.require(result.unknown.count == 4)
    Swag.require(result.unknown[0] == "--seed")
    Swag.require(result.unknown[1] == "123")
    Swag.require(result.unknown[2] == "--rebuild")
    Swag.require(result.unknown[3] == "--out:dir with space")
}

// Captured unknown tokens keep their original spelling so a caller can forward them unchanged.
#test
{
    var options: BasicOptions
    let result = expect CommandLine.parse(ref options,
                                          ["  --seed  ", "  123  ", "--out:dir with space  "],
                                          {captureUnknown: true})

    Swag.require(result.unknown.count == 3)
    Swag.require(result.unknown[0] == "  --seed  ")
    Swag.require(result.unknown[1] == "  123  ")
    Swag.require(result.unknown[2] == "--out:dir with space  ")
}

// An array option appends at each occurrence instead of restarting.
#test
{
    var options: ArrayOptions
    let result = expect CommandLine.parse(ref options, ["-labels", "Bob", "-labels", "Alice"])
    Swag.require(assertStringValues(options.labels, ["Bob", "Alice"]))
    Swag.require(result.isSet(ref options.labels))
}

// A typed line splits on spaces and tabs; quotes keep spaces in a token, a token can mix quoted
// and unquoted runs, and a Windows path keeps its backslashes.
#test
{
    let tokens = expect CommandLine.tokenize(#raw """  scope.open --path "C:\My Files\a.txt" --name="two words" "" end  """)
    Swag.require(tokens.count == 6)
    Swag.require(tokens[0] == "scope.open")
    Swag.require(tokens[1] == "--path")
    Swag.require(tokens[2] == #raw """C:\My Files\a.txt""")
    Swag.require(tokens[3] == "--name=two words")
    Swag.require(tokens[4] == "")
    Swag.require(tokens[5] == "end")

    let tabbed = expect CommandLine.tokenize("a\tb")
    Swag.require(tabbed.count == 2 and tabbed[1] == "b")

    // Inside quotes, a backslash escapes a quote or a backslash only.
    let escaped = expect CommandLine.tokenize(#raw """say "a \"q\"" "a\\b" C:\dir\ "\d" """)
    Swag.require(escaped.count == 5)
    Swag.require(escaped[1] == "a \"q\"")
    Swag.require(escaped[2] == "a\\b")
    Swag.require(escaped[3] == "C:\\dir\\")
    Swag.require(escaped[4] == "\\d")

    Swag.require((expect CommandLine.tokenize("")).isEmpty())
    Swag.require((expect CommandLine.tokenize(" \t ")).isEmpty())
}

// A quote left open fails at the position of the quote.
#test
{
    var failure: Swag.Error
    discard catch CommandLine.tokenize("capture.save \"unfinished") into failure
    let error = failure.value()
    Swag.require(error is Errors.SyntaxError)
    Swag.require((assume cast(*Errors.SyntaxError, error)).seek == 13)
}

// A joined line is read back into the same tokens, quoting only the tokens that need it.
#test
{
    let plain = CommandLine.join(["capture.area", "10", "-20", "C:\\dir\\file"])
    Swag.require(plain == "capture.area 10 -20 C:\\dir\\file")

    let tokens: [8] string = ["scope.open", "", "two words", "say \"hi\"", "C:\\My Files\\", "a\\\\b c", "tab\there", "x\\\""]
    let line = CommandLine.join(tokens)
    Swag.require(Utf8.startsWith(line, "scope.open \"\" \"two words\" "))

    let back = expect CommandLine.tokenize(line)
    Swag.require(back.count == tokens.count)
    for token, index in tokens
    {
        Swag.require(back[index] == token)
    }
}

enum NestedQuality
{
    Low
    High
}

struct NestedFog
{
    enabled: bool
    density: f32 = 0.025
}

struct NestedRender
{
    quality: NestedQuality = .Low
    fog:     NestedFog
    #[CommandLine.ArgParams(hidden: true)]
    budget: u32 = 7
}

struct NestedSettings
{
    grid:   bool
    render: NestedRender
    label:  String
}

// A name reaches a nested struct at each '.', and a hidden field is out of reach.
#test
{
    var settings: NestedSettings
    let result = expect CommandLine.parse(ref settings, ["--render.fog.enabled", "true", "--render.fog.density=0.5", "--Render.Quality", "High"])
    Swag.require(settings.render.fog.enabled and
                 settings.render.fog.density == 0.5 and
                 settings.render.quality == .High)
    Swag.require(result.isSet(ref settings.render) and not result.isSet(ref settings.grid))
    Swag.require(result.isSet(ref settings.render.fog.density))

    requireError(try CommandLine.parse(ref settings, ["--render.budget", "9"]))
    Swag.require(settings.render.budget == 7)
    requireError(try CommandLine.parse(ref settings, ["--grid.on", "true"]))
}

// The options of a struct are listed from its type, nested ones by their path, with what each takes.
#test
{
    let options = CommandLine.options(#typeof(NestedSettings))
    Swag.require(options.count == 5)
    Swag.require(options[0].name == "grid" and
                 options[1].name == "render.quality" and
                 options[3].name == "render.fog.density")
    Swag.require(options[4].name == "label")
    Swag.require(CommandLine.valueHelp(options[1].type) == "Low|High")
    let help = CommandLine.optionHelp(#typeof(NestedSettings))
    Swag.require(Utf8.startsWith(help, "--grid true|false\n--render.quality Low|High\n--render.fog.enabled true|false"))
}

private struct FlagAndNumbers
{
    verbose: bool
    x:       bool
    numbers: Array!{s32}
}

// A value that an option carries belongs to it, even when it looks like another option.
#test
{
    var options: FlagAndNumbers
    requireError(try CommandLine.parse(ref options, ["--verbose=-x"]), Errors.SyntaxError)
}

// An array fails on a value that ends its text, rather than dropping the values after it.
#test
{
    var options: FlagAndNumbers
    requireError(try CommandLine.parse(ref options, ["--numbers", "1", "#", "2"]), Errors.SyntaxError)
}
