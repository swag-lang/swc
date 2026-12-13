#global namespace Lens

using Core

// MCP input schema for listing the current GUI commands.
public const ListCommandSchema = #raw """{"type":"object","properties":{"query":{"type":"string"},"target":{"type":"string"}},"additionalProperties":false}"""

// MCP input schema for calling a GUI command by its stable identifier.
public const RunCommandSchema = #raw """{"type":"object","properties":{"name":{"type":"string"},"target":{"type":"string"},"arguments":{"type":"array","items":{"type":"string"}}},"required":["name"],"additionalProperties":false}"""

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
        target:           String           // Target identifier accepted by command dispatch.
        targetLabel:      String           // Display name of the target, when supplied.
        title:            String           // Label shown to the reader.
        description:      String           // Help for using the command, or its label as a fallback.
        argumentHelp:     String           // Meaning and format of the command argument tokens.
        argumentRequired: bool             // Whether dispatch needs argument tokens.
        examples:         Array!{CommandExample} // Sample invocations available in the current context.
        enabled:          bool             // Whether the current window can accept the command.
        reason:           String           // Reason the command is disabled, if the action supplies one.
    }
}

// Identifies the active application context in a command catalog exposed by Lens.
public const ApplicationTarget = "app"

private struct CommandRoute
{
    info:   CommandInfo
    target: maybe *Wnd
}

private struct CommandQuery
{
    query:  String
    target: String
}

private struct CommandCall
{
    name:      String
    target:    String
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
            target: ApplicationTarget,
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

private func addRoutes(catalog: *Commands.Catalog, routes: [..] const CommandRoute, queued: bool) fail
{
    var bindings: Array!{Commands.Binding}
    bindings.reserve(routes.count)
    for ref route in routes
    {
        let target = unwrap route.target
        let name   = route.info.name.toString()
        let spec   = Commands.Spec{name: name, title: route.info.title, description: route.info.description,
                                   argumentHelp: route.info.argumentHelp, argumentRequired: route.info.argumentRequired}
        let invoke: Commands.Invoke = func|target, queued|(name, arguments, _) fail
        {
            if queued
            {
                target.postCommandEvent(name, arguments)
            }
            else
            {
                target.sendCommandEvent(name, arguments)
            }
        }
        bindings.add({spec: spec, disabled: not route.info.enabled, reason: route.info.reason, invoke: invoke})
    }

    if not bindings.isEmpty()
    {
        try catalog.add(ApplicationTarget, "", bindings.toSlice())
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
    // Adds the active window's commands to a shared catalog under [[Gui.Lens.ApplicationTarget]].
    //
    // The catalog borrows the window targets and must be used on their GUI thread while they
    // are alive. Pass a query to include contextual commands discovered through File or Line.
    mtd registerCommands(catalog: *Commands.Catalog, query: string = "") fail
    {
        let routes = .commandRoutes(query, examples: false)
        try addRoutes(catalog, routes.toSlice(), queued: false)
    }

    // Lists commands for MCP, with stable names and current lens and window help.
    //
    // `input` is a JSON object with optional `query` and `target` strings. Set `examples` to
    // false when contextual arguments might disclose private identifiers. When supplied,
    // `modules` provides additional live targets. The lens stays closed.
    mtd listMcpCommands(input: string, examples = true, modules: maybe *const Commands.Catalog = null)->String fail
    {
        let request = try Mcp.decode!{CommandQuery}(input)
        defer Memory.delete(request)

        let query   = Query.create(request.query)
        var catalog = modules ? deref modules : Commands.Catalog{}
        var routes: Array!{CommandRoute}
        if request.target.isEmpty() or request.target == ApplicationTarget
        {
            routes = .commandRoutes(request.query, examples)
            try addRoutes(ref catalog, routes.toSlice(), queued: false)
        }

        var result: CommandList
        for ref entry in catalog.entries(request.target)
        {
            let spec = ref entry.spec
            if not request.query.isEmpty() and not match(query, spec.name).matched and
               not match(query, spec.title).matched and not match(query, spec.description).matched
            {
                continue
            }

            var info = CommandInfo{name: spec.name, target: entry.target, targetLabel: entry.label, title: spec.title,
                                   description: spec.description, argumentHelp: spec.argumentHelp,
                                   argumentRequired: spec.argumentRequired, enabled: not entry.disabled, reason: entry.reason}
            if entry.target == ApplicationTarget
            {
                for ref route in routes where route.info.name == spec.name
                {
                    info.examples = route.info.examples
                    break
                }
            }

            result.commands.add(#move info)
        }

        return try Mcp.encode(result)
    }

    // Runs the named command from a JSON object with `name`, optional `target`, and optional `arguments`.
    //
    // The default target is the active application window. Its commands are queued and return
    // their queue status. An explicit target from `modules` returns the operation's result.
    mtd runMcpCommand(input: string, modules: maybe *const Commands.Catalog = null)->String fail
    {
        var reader: Serialization.Read.Json
        try reader.startRead(input)
        discard try reader.beginStruct(null, null)
        if not reader.objectHasOnlyProperties(["name", "target", "arguments"])
        {
            fail Errors.BadParameterError{"Command calls accept name, target and arguments"}
        }

        let request = try Mcp.decode!{CommandCall}(input, ["name"])
        defer Memory.delete(request)
        if not request.target.isEmpty() and request.target != ApplicationTarget
        {
            if modules
            {
                return try Mcp.runTargetCommand(modules, input)
            }

            return try Mcp.encode(CommandReply{name: request.name, status: "unavailable"})
        }

        let name   = request.name.toString()
        let routes = .commandRoutes("", examples: false)
        for ref route, index in routes where route.info.name == name
        {
            if not route.info.enabled
            {
                return try Mcp.encode(CommandReply{name: name, status: "disabled", reason: route.info.reason})
            }

            if route.info.argumentRequired and request.arguments.isEmpty()
            {
                return try Mcp.encode(CommandReply{name: name, status: "argument_required", reason: route.info.argumentHelp})
            }

            let arguments = CommandLine.argumentViews(request.arguments.toSlice())
            var catalog: Commands.Catalog
            try addRoutes(ref catalog, routes[index until index + 1], queued: true)
            try catalog.run(ApplicationTarget, name, arguments.toSlice())
            return try Mcp.encode(CommandReply{name: name, status: "queued"})
        }

        return try Mcp.encode(CommandReply{name: name, status: "unavailable"})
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
