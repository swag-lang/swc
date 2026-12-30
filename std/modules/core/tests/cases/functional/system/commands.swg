#global private

struct CommandArguments
{
    value: s32
}

struct CommandResult
{
    value: s32
}

func setValue(destination: *s32)->Commands.Binding
{
    return {
        spec: {name: "test.set", title: "Set Value", description: "Stores the given value in the target.", argumentHelp: "value: the integer to store.", argumentRequired: true},
        invoke: func|destination|(_, arguments, receive) fail
        {
            var input: CommandArguments
            discard try Commands.parse(ref input, arguments)
            deref destination = input.value
            if receive
            {
                try receive(CommandResult{value: input.value})
            }
        }}
}

// Both the native API and the MCP adapter use the explicit target and the same typed operation.
#test
{
    var first, second: s32
    let a:             [1] Commands.Binding = [setValue(ref first)]
    let b:             [1] Commands.Binding = [setValue(ref second)]
    var catalog:       Commands.Catalog
    expect catalog.add("a", "First", a)
    expect catalog.add("b", "Second", b)
    Swag.require(catalog.entries().count == 2 and catalog.entries("b")[0].label == "Second")
    requireError(try catalog.add("a", "Duplicate", b))
    Swag.require(catalog.entries().count == 2)
    requireError(try catalog.add("c", "Repeated", [a[0], a[0]]))
    Swag.require(catalog.entries("c").isEmpty())

    requireError(try catalog.run("b", "test.set", ["value: bad"]))
    Swag.require(second == 0)
    requireError(try catalog.run("b", "test.set"))
    Swag.require(second == 0)

    var value: s32
    expect catalog.run("a", "test.set", ["value: -7"], func|ref value|(result) fail
    {
        if result is CommandResult as output
        {
            value = output.value
        }
    })
    Swag.require(first == -7 and second == 0 and value == -7)

    let listed = expect Mcp.listTargetCommands(ref catalog, #raw """{"target":"b"}""")
    Swag.require(Utf8.contains(listed, "test.set") and Utf8.contains(listed, "Second"))
    Swag.require(not Utf8.contains(listed, "First"))
    let executed = expect Mcp.runTargetCommand(ref catalog, #raw """{"target":"b","name":"test.set","arguments":{"value":23}}""")
    Swag.require(executed == #raw """{"value":23}""" and second == 23 and first == -7)

    Swag.require(catalog.remove("a") and not catalog.remove("a"))
    requireError(try catalog.run("a", "test.set", ["value: 1"]))
    Swag.require(first == -7 and catalog.entries().count == 1)
}

// A catalog owns short-lived descriptions and applies availability before invoking a handler.
#test
{
    var catalog: Commands.Catalog
    var calls:   u32
    scope
    {
        var title   = String.from("Read State")
        let invoke: Commands.Invoke = func|ref calls|(_, _, _) fail { calls += 1 }
        let binding = Commands.Binding{spec: {name: "test.read", title: title, description: "Reads the state of the target."}, disabled: true,
                                       reason: "The target is loading.", invoke: invoke}
        expect catalog.add("view", "Test View", [binding])
        title.clear()
    }

    let entries = catalog.entries()
    Swag.require(entries[0].spec.title == "Read State" and entries[0].disabled)
    requireError(try catalog.run("view", "test.read"))
    Swag.require(calls == 0)
}

// Every command says what it is for, and what its arguments take, or the catalog refuses it.
#test
{
    var catalog: Commands.Catalog
    let invoke:  Commands.Invoke = func(_, _, _) fail {}

    let noPurpose: [1] Commands.Binding = [{spec: {name: "test.a", title: "Do It"}, invoke: invoke}]
    requireError(try catalog.add("t", "T", noPurpose))
    Swag.require(catalog.entries().count == 0)

    let sameAsTitle: [1] Commands.Binding = [{spec: {name: "test.a", title: "Do It", description: "Do It"}, invoke: invoke}]
    requireError(try catalog.add("t", "T", sameAsTitle))

    let noHelp: [1] Commands.Binding = [{spec: {name: "test.a", title: "Do It", description: "Changes the thing.", argumentRequired: true}, invoke: invoke}]
    requireError(try catalog.add("t", "T", noHelp))

    let good: [1] Commands.Binding = [{spec: {name: "test.a", title: "Do It", description: "Changes the thing.", argumentHelp: "A number.", argumentRequired: true}, invoke: invoke}]
    expect catalog.add("t", "T", good)
    Swag.require(good[0].spec.hasPurpose() and good[0].spec.hasArgumentHelp())
}

struct ViewSettings
{
    zoom: s32 = 100
    fog:  CommandFog
}

struct CommandFog
{
    enabled: bool
}

struct ViewOwner
{
    settings: ViewSettings
    adopted:  u32
}

impl Commands.IAdoptSettings for ViewOwner
{
    mtd impl adoptSettings(changed: any) fail
    {
        if changed is ViewSettings as settings
        {
            if settings.zoom <= 0
            {
                fail Errors.BadParameterError{"The zoom must be positive"}
            }

            .settings = deref settings
            .adopted  += 1
        }
    }
}

// A settings record becomes two commands of its target: one reads it, one changes any of its fields.
#test
{
    var owner:   ViewOwner
    var catalog: Commands.Catalog
    let reset:   Commands.Invoke = func|ref owner|(_, _, _) fail { owner.settings = {} }
    expect catalog.add("view", "View", [Commands.Binding{spec: {name: "test.reset", title: "Reset", description: "Restores the default settings of the view."}, invoke: reset}])
    expect Commands.addSettings(ref catalog, "view", "View", "test.settings", ref owner.settings, ref owner, "View Settings", "Change View Settings")

    let entries = catalog.entries("view")
    Swag.require(entries.count == 3 and entries[2].spec.name == "test.settings.set")
    Swag.require(entries[2].spec.argumentType == #typeof(ViewSettings))
    Swag.require(Utf8.contains(entries[2].spec.argumentHelp, "fog.enabled: true|false"))

    expect catalog.run("view", "test.settings.set", ["fog.enabled: true", "zoom:", "150"])
    Swag.require(owner.adopted == 1 and owner.settings.fog.enabled and owner.settings.zoom == 150)

    requireError(try catalog.run("view", "test.settings.set", ["zoom: 0"]))
    Swag.require(owner.settings.zoom == 150)

    var zoom: s32
    expect catalog.run("view", "test.settings.get", [], func|ref zoom|(value) fail
    {
        if value is ViewSettings as read
        {
            zoom = read.zoom
        }
    })
    Swag.require(zoom == 150)

    // A second record cannot take names the target already binds.
    requireError(try Commands.addSettings(ref catalog, "view", "View", "test.settings", ref owner.settings, ref owner, "", ""))
}

enum CommandSide
{
    Left
    Right
}

struct NamedArguments
{
    track:  u32
    text:   String
    ratio:  f32
    reveal: bool = true
    side:   CommandSide
    paths:  Array!{String}
    counts: Array!{s32}
    fog:    CommandFog
}

// An argument is `name: value`, in one token or two, and a value is kept as it is given.
#test
{
    var input: NamedArguments
    let parsed = expect Commands.parse(ref input, ["track: 3", "text:", "C:\\Files: a", "reveal: false", "SIDE: Right", "ratio:0.5", "fog.enabled: true"])
    Swag.require(input.track == 3 and input.text == "C:\\Files: a" and input.ratio == 0.5)
    Swag.require(not input.reveal and input.side == .Right and input.fog.enabled)
    Swag.require(parsed.isSet(ref input.reveal) and not parsed.isSet(ref input.paths))

    // Only the first space after the colon separates; a quote or an equal sign is part of the text.
    discard expect Commands.parse(ref input, ["text: ", "text:  \"!=x"])
    Swag.require(input.text == " \"!=x")
    discard expect Commands.parse(ref input, ["text: "])
    Swag.require(input.text.isEmpty())

    requireError(try Commands.parse(ref input, ["track:"]))
    requireError(try Commands.parse(ref input, ["track: x"]))
    requireError(try Commands.parse(ref input, ["side: Up"]))
    requireError(try Commands.parse(ref input, ["unknown: 1"]))
    requireError(try Commands.parse(ref input, ["--track=3"]))
    requireError(try Commands.parse(ref input, ["reveal"]))
}

// A list takes the tokens up to the next name, or its name again for each value.
#test
{
    var input: NamedArguments
    discard expect Commands.parse(ref input, ["paths:", "C:\\a b", "D:\\c", "counts: 1", "counts: -2", "track: 4"])
    Swag.require(input.paths.count == 2 and input.paths[0] == "C:\\a b" and input.paths[1] == "D:\\c")
    Swag.require(input.counts.count == 2 and input.counts[1] == -2 and input.track == 4)
}

// The struct literal of a caller becomes the arguments it names, and only them.
#test
{
    let path   = String.from("C:\\My Files")
    let tokens = Commands.arguments!{NamedArguments}({track: 3_u32, text: path, reveal: false, side: CommandSide.Right, ratio: 0.25})
    Swag.require(tokens.count == 5)
    Swag.require(tokens[0] == "track: 3" and tokens[1] == "text: C:\\My Files" and tokens[2] == "reveal: false")
    Swag.require(tokens[3] == "side: Right" and tokens[4] == "ratio: 0.25", Format.toString("% %", tokens[3], tokens[4]))
    Swag.require(Commands.arguments!{NamedArguments}({ratio: 0.1_f32})[0] == "ratio: 0.1")
    Swag.require(Commands.arguments!{NamedArguments}({ratio: 1.0_f64 / 3})[0] == "ratio: 0.3333333333333333")

    var input: NamedArguments
    let views = CommandLine.argumentViews(tokens.toSlice())
    discard expect Commands.parse(ref input, views.toSlice())
    Swag.require(input.text == path and input.side == .Right and input.ratio == 0.25)

    Swag.require(Commands.isNamed(#typeof(NamedArguments), "track: 3") and not Commands.isNamed(#typeof(NamedArguments), "C:\\track"))
    Swag.require(not Commands.isNamed(#typeof(NamedArguments), "https://example.org"))
}

// The arguments of an MCP call are a JSON object of named values.
#test
{
    let tokens = expect Commands.argumentsFromJson(#raw """{"track":3,"text":"C:\\a \"b\"","reveal":false,"side":null,"paths":["a","b: c"],"fog":{"enabled":true}}""")
    var input: NamedArguments
    let views  = CommandLine.argumentViews(tokens.toSlice())
    discard expect Commands.parse(ref input, views.toSlice())
    Swag.require(input.track == 3 and input.text == "C:\\a \"b\"" and not input.reveal and input.fog.enabled)
    Swag.require(input.paths.count == 2 and input.paths[1] == "b: c")

    requireError(try Commands.argumentsFromJson("[1]"))
    requireError(try Commands.argumentsFromJson(#raw """{"paths":[[1]]}"""))
    requireError(try Mcp.callArguments(#raw """{"arguments":["track: 3"]}"""))
    Swag.require((expect Mcp.callArguments("{}")).isEmpty())

    // An example is written the way a client types it: numbers and booleans bare, texts quoted.
    let example = Commands.argumentsToJson(["track: 3", "ratio: -0.25", "reveal: true", "text: 12"], #typeof(NamedArguments))
    Swag.require(example == #raw """{"track":3,"ratio":-0.25,"reveal":true,"text":"12"}""")
    Swag.require(Commands.argumentsToJson(["track: 007"], #typeof(NamedArguments)) == #raw """{"track":"007"}""")

    // A control character is escaped, so that the object reads back as the same token.
    let control = Commands.argumentsToJson(["text: a\x01\"\n"])
    let back    = expect Commands.argumentsFromJson(control)
    Swag.require(back.count == 1 and back[0] == "text: a\x01\"\n")

    let infos = Commands.describeArguments(#typeof(NamedArguments))
    Swag.require(infos[0].name == "track" and infos[0].type == "integer" and infos[3].type == "boolean")
    Swag.require(infos[4].type == "string" and
                 infos[4].values.count == 2 and
                 infos[5].list and
                 infos[7].name == "fog.enabled")
}
