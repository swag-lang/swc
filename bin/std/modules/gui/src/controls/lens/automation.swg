#global namespace Lens

using Core

// MCP input schema for listing the current GUI commands.
public const ListCommandSchema = #raw """{"type":"object","properties":{"query":{"type":"string"}},"additionalProperties":false}"""

// MCP input schema for calling a GUI command by its stable identifier.
public const RunCommandSchema = #raw """{"type":"object","properties":{"name":{"type":"string"},"arguments":{"type":"array","items":{"type":"string"}}},"required":["name"],"additionalProperties":false}"""

// A contextual example of arguments for a GUI command.
public struct CommandExample
{
    public arguments: Array!{String}   // Argument tokens in command-line order.
}

// The stable name, state, and usage of a GUI command in the current window.
public struct CommandInfo
{
    public
    {
        name:             String           // Identifier accepted by command dispatch.
        title:            String           // Label shown to the reader.
        description:      String           // Help for using the command, or its label as a fallback.
        argumentHelp:     String           // Meaning and format of the command argument tokens.
        argumentRequired: bool             // Whether dispatch needs argument tokens.
        examples:         Array!{CommandExample} // Sample invocations available in the current context.
        enabled:          bool             // Whether the current window can accept the command.
        reason:           String           // Reason the command is disabled, if the action supplies one.
    }
}

private struct CommandRoute
{
    info:   CommandInfo
    target: maybe *Wnd
}

private struct CommandQuery
{
    query: String
}

private struct CommandCall
{
    name:      String
    arguments: Array!{String}
}

private struct CommandList
{
    commands: Array!{CommandInfo}
}

private struct CommandReply
{
    name:   String
    status: String
    reason: String
}

private impl CommandRoute
{
    func add(routes: *Array!{CommandRoute}, name: string, target: *Wnd, example: [..] const String = [], rowTitle: string = "", rowDisabled = false)
    {
        if not name.count
        {
            return
        }

        for ref route in deref routes where route.info.name == name
        {
            route.info.addExample(example)
            return
        }

        let state = target.sendComputeCommandStateEvent(name)
        if state.hidden or not state.accepted and state.updatedFields == .None
        {
            return
        }

        var title = state.updatedFields.has(.LongName) ? state.longName : state.name
        if title.isEmpty()
        {
            title = rowTitle
        }

        if title.isEmpty()
        {
            return
        }

        var description = state.help
        if description.isEmpty()
        {
            description = state.toolTip.isEmpty() ? title : state.toolTip
        }

        var info = CommandInfo{
            name: name,
            title: title,
            description: description,
            argumentHelp: state.argumentHelp,
            argumentRequired: state.argumentRequired,
            enabled: not rowDisabled and not state.disabled,
            reason: state.reason,
        }
        info.addExample(example)
        routes.add({info: #move info, target: target})
    }
}

private impl CommandInfo
{
    mtd addExample(arguments: [..] const String)
    {
        if not arguments.count or .examples.count >= 32
        {
            return
        }

        for example in .examples where Slice.equals(example.arguments.toSlice(), arguments)
        {
            return
        }

        var example: CommandExample
        example.arguments.add(arguments)
        .examples.add(#move example)
    }
}

public impl View
{
    // Lists GUI commands for MCP, with stable names and current lens and window help.
    //
    // `input` is a JSON object with an optional `query` string. Set `examples` to false when
    // contextual arguments might disclose private identifiers. The lens stays closed.
    mtd listMcpCommands(input: string, examples = true)->String fail
    {
        let request = try Mcp.decode!{CommandQuery}(input)
        defer Memory.delete(request)

        let query = Query.create(request.query)
        var result: CommandList
        for route in .commandRoutes(request.query, examples)
        {
            if request.query.isEmpty() or match(query, route.info.name).matched or
               match(query, route.info.title).matched or match(query, route.info.description).matched
            {
                result.commands.add(route.info)
            }
        }

        return try Mcp.encode(result)
    }

    // Posts the named GUI command from an MCP input object with `name` and optional `arguments` array.
    //
    // The result reports whether the command was queued, disabled, missing arguments, or
    // unavailable in the current window. The application handles the posted event as usual.
    mtd runMcpCommand(input: string)->String fail
    {
        var reader: Serialization.Read.Json
        try reader.startRead(input)
        discard try reader.beginStruct(null, null)
        if not reader.objectHasOnlyProperties(["name", "arguments"])
        {
            fail Errors.BadParameterError{"GUI command calls accept name and arguments"}
        }

        let request = try Mcp.decode!{CommandCall}(input, ["name"])
        defer Memory.delete(request)
        for route in .commandRoutes("", examples: false) where route.info.name == request.name
        {
            if not route.info.enabled
            {
                return try Mcp.encode(CommandReply{name: request.name, status: "disabled", reason: route.info.reason})
            }

            if route.info.argumentRequired and request.arguments.isEmpty()
            {
                return try Mcp.encode(CommandReply{name: request.name, status: "argument_required", reason: route.info.argumentHelp})
            }

            let arguments = CommandLine.argumentViews(request.arguments.toSlice())
            route.target!.postCommandEvent(request.name, arguments.toSlice())
            return try Mcp.encode(CommandReply{name: request.name, status: "queued"})
        }

        return try Mcp.encode(CommandReply{name: request.name, status: "unavailable"})
    }

    private mtd commandRoutes(query: string, examples: bool)->Array!{CommandRoute}
    {
        var result: #returntype
        let owner = .ownerOrParent()
        if not owner
        {
            return result
        }

        var rows: Results
        rows.reset("", .Action, collectingCommands: true)
        for provide in .restSources
        {
            provide(ref rows)
        }

        for source in .sources where source.prefix == .Action or source.prefix == .None
        {
            source.provide(ref rows)
        }

        appendCommandRows(ref result, ref rows, owner, examples)
        if query.count
        {
            for source in .sources where source.prefix == .File or source.prefix == .Line
            {
                rows.reset(query, source.prefix, collectingCommands: true)
                source.provide(ref rows)
                appendCommandRows(ref result, ref rows, owner, examples)
            }
        }

        for ref command in .commands
        {
            CommandRoute.add(ref result, command.commandId, owner)
        }

        return result
    }
}

private func appendCommandRows(routes: *Array!{CommandRoute}, rows: *const Results, owner: *Wnd, examples: bool)
{
    for section in rows.sections
    {
        for ref entry in section!.entries
        {
            let name = entry.commandId() orelse entry.bindId.toString()
            let example: [..] const String = examples ? entry.arguments.toSlice() : []
            CommandRoute.add(routes, name, entry.target orelse owner, example, entry.title, entry.disabled)
        }
    }
}
