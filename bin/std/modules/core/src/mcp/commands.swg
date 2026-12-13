#global namespace Mcp

private struct TargetCommandQuery
{
    target: String
}

private struct TargetCommandCall
{
    target:    String
    name:      String
    arguments: Array!{String}
}

private struct TargetCommandList
{
    commands: Array!{Commands.Entry}
}

// Encodes the catalog's commands as JSON for MCP discovery.
//
// `input` is a JSON object with an optional `target` identifier. Omitting it lists every target.
public func listTargetCommands(catalog: *const Commands.Catalog, input: string)->String fail
{
    let request = try decode!{TargetCommandQuery}(input)
    defer Memory.delete(request)
    return try encode(TargetCommandList{commands: catalog.entries(request.target)})
}

// Runs the catalog command identified by the JSON object's `target` and `name`.
//
// `arguments` optionally supplies the ordered command-line tokens. Returns the command's
// result record encoded as JSON, or an empty JSON object when it supplies no result.
// A result of a non-record type fails.
public func runTargetCommand(catalog: *const Commands.Catalog, input: string)->String fail
{
    let request = try decode!{TargetCommandCall}(input, ["target", "name"])
    defer Memory.delete(request)
    let arguments = CommandLine.argumentViews(request.arguments.toSlice())
    var result    = String.from("{}")
    try catalog.run(request.target, request.name, arguments.toSlice(), func|ref result|(value) fail
    {
        if not Reflection.isStruct(Swag.kindOf(value))
        {
            fail Errors.BadParameterError{"An MCP command result needs a serializable record"}
        }

        result = try encode(value)
    })

    return result
}
