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
        spec: {name: "test.set", title: "Set Value", description: "Stores the given value in the target.", argumentHelp: "--value=<integer>: the value to store.", argumentRequired: true},
        invoke: func|destination|(_, arguments, receive) fail
        {
            var input: CommandArguments
            discard try CommandLine.parse(ref input, arguments)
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
    var duplicate: Swag.Error
    catch catalog.add("a", "Duplicate", b) into duplicate
    Swag.require(duplicate.value() != null and catalog.entries().count == 2)
    var invalid: Swag.Error
    catch catalog.add("c", "Repeated", [a[0], a[0]]) into invalid
    Swag.require(invalid.value() != null and catalog.entries("c").isEmpty())

    var wrong: Swag.Error
    catch catalog.run("b", "test.set", ["--value=bad"]) into wrong
    Swag.require(wrong.value() != null and second == 0)
    var missing: Swag.Error
    catch catalog.run("b", "test.set") into missing
    Swag.require(missing.value() != null and second == 0)

    var value: s32
    expect catalog.run("a", "test.set", ["--value=-7"], func|ref value|(result) fail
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
    let executed = expect Mcp.runTargetCommand(ref catalog, #raw """{"target":"b","name":"test.set","arguments":["--value","23"]}""")
    Swag.require(executed == #raw """{"value":23}""" and second == 23 and first == -7)

    Swag.require(catalog.remove("a") and not catalog.remove("a"))
    var removed: Swag.Error
    catch catalog.run("a", "test.set", ["--value=1"]) into removed
    Swag.require(removed.value() != null and first == -7 and catalog.entries().count == 1)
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
    var denied: Swag.Error
    catch catalog.run("view", "test.read") into denied
    Swag.require(denied.value() != null and calls == 0)
}

// Every command says what it is for, and what its arguments take, or the catalog refuses it.
#test
{
    var catalog: Commands.Catalog
    let invoke:  Commands.Invoke = func(_, _, _) fail {}
    var failure: Swag.Error

    let noPurpose: [1] Commands.Binding = [{spec: {name: "test.a", title: "Do It"}, invoke: invoke}]
    catch catalog.add("t", "T", noPurpose) into failure
    Swag.require(failure.value() != null and catalog.entries().count == 0)

    let sameAsTitle: [1] Commands.Binding = [{spec: {name: "test.a", title: "Do It", description: "Do It"}, invoke: invoke}]
    var failure2:    Swag.Error
    catch catalog.add("t", "T", sameAsTitle) into failure2
    Swag.require(failure2.value() != null)

    let noHelp:   [1] Commands.Binding = [{spec: {name: "test.a", title: "Do It", description: "Changes the thing.", argumentRequired: true}, invoke: invoke}]
    var failure3: Swag.Error
    catch catalog.add("t", "T", noHelp) into failure3
    Swag.require(failure3.value() != null)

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
    Swag.require(Utf8.contains(entries[2].spec.argumentHelp, "--fog.enabled true|false"))

    expect catalog.run("view", "test.settings.set", ["--fog.enabled", "--zoom", "150"])
    Swag.require(owner.adopted == 1 and owner.settings.fog.enabled and owner.settings.zoom == 150)

    var failure: Swag.Error
    catch catalog.run("view", "test.settings.set", ["--zoom", "0"]) into failure
    Swag.require(failure.value() != null and owner.settings.zoom == 150)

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
    catch Commands.addSettings(ref catalog, "view", "View", "test.settings", ref owner.settings, ref owner, "", "") into failure
    Swag.require(failure.value() != null)
}
