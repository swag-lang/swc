#global namespace Mcp

private struct TargetCommandQuery
{
    target: String
}

private struct TargetCommandCall
{
    target: String
    name:   String
}

// A command as MCP lists it: its description, and each argument its owner declares.
private struct TargetCommand
{
    entry:     Commands.Entry
    arguments: Array!{Commands.ArgumentInfo}
}

private struct TargetCommandList
{
    commands: Array!{TargetCommand}
}

// Encodes the catalog's commands as JSON for MCP discovery.
//
// `input` is a JSON object with an optional `target` identifier. Omitting it lists every target.
// Each command comes with the name, type, accepted values and help of its declared arguments.
public func listTargetCommands(catalog: *const Commands.Catalog, input: string)->String fail
    where ends any Array!{Serialization.UnknownField}
    where ends any ConcatBuffer.firstBucket
{
    let request = try decode!{TargetCommandQuery}(input)
    defer Memory.delete(request)

    var list: TargetCommandList
    for ref entry in catalog.entries(request.target)
    {
        list.commands.add({entry: entry, arguments: Commands.describeArguments(entry.spec.argumentType)})
    }

    return try encode(list)
}

// Runs the catalog command identified by the JSON object's `target` and `name`.
//
// `arguments` optionally supplies an object with the value of each argument by its name. Returns
// the command's result record encoded as JSON, or an empty JSON object when it supplies no result.
// A result of a non-record type fails.
public func runTargetCommand(catalog: *const Commands.Catalog, input: string)->String fail
    where ends any Array!{Serialization.UnknownField}
    where ends any ConcatBuffer.firstBucket
{
    let request = try decode!{TargetCommandCall}(input, ["target", "name"])
    defer Memory.delete(request)
    let tokens    = try callArguments(input)
    let arguments = CommandLine.argumentViews(tokens.toSlice())
    var result    = String.from("{}")
    try catalog.run(request.target, request.name, arguments.toSlice(), func|ref result|(value) fail { result = try encodeResult(value) })
    return result
}

// Reads the `arguments` object of the command call `input` as the argument tokens of the command.
//
// A call without arguments, or with a null, gives none. Fails when `input` is not a JSON object or
// its `arguments` is anything but an object of named values, as [[Core.Commands.argumentsFromJson]]
// reads them.
public func callArguments(input: string)->Array!{String} fail
{
    var reader: Serialization.Read.Json
    try reader.startRead(input)
    discard try reader.beginStruct(null, null)
    let source = Latin1.trim(try reader.objectPropertySource("arguments") orelse "null")
    if source == "null"
    {
        return {}
    }

    if source[0] != '{'
    {
        fail Errors.BadParameterError{"Give the arguments as an object of named values"}
    }

    return try Commands.argumentsFromJson(source)
}

// Encodes the typed result a command sends to its [[Core.Commands.Receive]] as a JSON object.
//
// Fails when `value` is not a record, the only kind of result JSON carries as an object.
public func encodeResult(value: any)->String fail
    where ends any ConcatBuffer.firstBucket
{
    if not Reflection.isStruct(Swag.kindOf(value))
    {
        fail Errors.BadParameterError{"An MCP command result needs a serializable record"}
    }

    return try encode(value)
}
