#global if #command == Swag.CompilerCommand.Test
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
        spec: {name: "test.set", title: "Set Value", argumentRequired: true},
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
        let binding = Commands.Binding{spec: {name: "test.read", title: title}, disabled: true,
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
