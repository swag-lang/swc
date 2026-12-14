#global namespace Lens

using Core

// MCP input schema for listing the current GUI commands.
public const ListCommandSchema = #raw """{"type":"object","properties":{"query":{"type":"string"},"target":{"type":"string"}},"additionalProperties":false}"""

// MCP input schema for calling a GUI command by its stable identifier.
public const RunCommandSchema = #raw """{"type":"object","properties":{"name":{"type":"string"},"target":{"type":"string"},"arguments":{"type":"array","items":{"type":"string"}}},"required":["name"],"additionalProperties":false}"""

// A contextual example of arguments for a GUI command.
public struct CommandExample
{
    public arguments: Array!{String}     // Argument tokens in command-line order.
}

// The stable name, state, and usage of a GUI command in the current window.
public struct CommandInfo
{
    public
    {
        name:             String     // Identifier accepted by command dispatch.
        target:           String     // Target identifier accepted by command dispatch.
        targetLabel:      String     // Display name of the target, when supplied.
        title:            String     // Label shown to the reader.
        description:      String     // Help for using the command, or its label as a fallback.
        argumentHelp:     String     // Meaning and format of the command argument tokens.
        argumentRequired: bool       // Whether dispatch needs argument tokens.
        examples:         Array!{CommandExample}     // Sample invocations available in the current context.
        enabled:          bool       // Whether the current window can accept the command.
        reason:           String     // Reason the command is disabled, if the action supplies one.
    }
}

// Identifies the active application context in a command catalog exposed by Lens.
public const ApplicationTarget = "app"

// What [[Gui.Lens.View.runCommand]] did with a command of the active window.
public enum CommandStatus
{
    Queued               // Posted to the window that owns it, with its argument tokens.
    Disabled             // Declined by its window now; the outcome carries the reason.
    ArgumentRequired     // Left unrun for want of argument tokens; the outcome carries the argument help.
    Unavailable          // Not a command of the active window.
}

// The answer of [[Gui.Lens.View.runCommand]]: what became of the command, and why.
public struct CommandOutcome
{
    public
    {
        status: CommandStatus     // Whether the command was queued and, if not, why.
        reason: String            // Reason a disabled command gives, or the argument help of one missing its arguments.
    }
}

// The most command lines the lens keeps, and the most examples it shows for one command.
private const HistoryCount = 8
private const ExampleCount = 8

struct CommandRoute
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
            reason: state.reason}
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
            if not request.query.isEmpty() and
               not match(query, spec.name).matched and
               not match(query, spec.title).matched and
               not match(query, spec.description).matched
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

        let arguments = CommandLine.argumentViews(request.arguments.toSlice())
        let outcome   = try .runCommand(request.name, arguments.toSlice())
        var status: string
        switch outcome.status
        {
        case .Queued:           status = "queued"
        case .Disabled:         status = "disabled"
        case .ArgumentRequired: status = "argument_required"
        case .Unavailable:      status = "unavailable"
        }

        return try Mcp.encode(CommandReply{name: request.name, status: status, reason: outcome.reason})
    }

    // Runs the command `name` of the active window with the argument tokens `arguments`.
    //
    // This is the route of every command run by name: MCP `run_command` and the command line of
    // the lens take it, and so does a console of an application. The command is found among those
    // the lens lists, the actions of its sources included, and checked against the state its window
    // computes now. It is then posted to that window with the tokens, as a key or a menu posts it,
    // and handled once the current event returns. A disabled command, or one that needs arguments
    // and has none, is left unrun.
    //
    // Fails when the command cannot be queued.
    mtd runCommand(name: string, arguments: [..] const string)->CommandOutcome fail
    {
        let routes = .commandRoutes("", examples: false)
        for route, index in routes where route.info.name == name
        {
            if not route.info.enabled
            {
                return CommandOutcome{.Disabled, route.info.reason}
            }

            if route.info.argumentRequired and arguments.count == 0
            {
                return CommandOutcome{.ArgumentRequired, route.info.argumentHelp}
            }

            var catalog: Commands.Catalog
            try addRoutes(ref catalog, routes[index until index + 1], queued: true)
            try catalog.run(ApplicationTarget, name, arguments)
            return CommandOutcome{.Queued}
        }

        return CommandOutcome{.Unavailable}
    }

    internal mtd commandRoutes(query: string, examples: bool)->Array!{CommandRoute}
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

// Writes the command `name` and its argument tokens as one command line.
private func commandLineText(name: string, arguments: [..] const String)->String
{
    var words: Array!{string}
    words.add(name)
    words.add(CommandLine.argumentViews(arguments).toSlice())
    return CommandLine.join(words.toSlice())
}

// Reports whether `word` can be the stable name of a command, which has dot-separated segments.
private func isStableName(word: string)->bool => Utf8.contains(word, '.'_u8)

// The command line of the lens: `>`, the stable name of a command, and its argument tokens.
impl View
{
    // Shows `line`, typed after `>`, as a command line when its first word is the stable name of a
    // command of the window, and reports whether it did.
    //
    // A first word without a dot stays a search, and costs no discovery of the commands.
    mtd addCommandLine(line: string)->bool
    {
        let typed = Latin1.trim(line)
        var end   = 0_u64
        while end < typed.count and typed[end] != ' ' and typed[end] != '\t'
        {
            end += 1
        }

        let name = Swag.makeString(typed.buffer, end)
        if not isStableName(name)
        {
            return false
        }

        let routes = .commandRoutes("", examples: true)
        for route in routes where route.info.name == name
        {
            .addInvocationSections(route, typed)
            return true
        }

        return false
    }

    // Adds the command line `line` that `route` runs, then the examples of its command.
    mtd addInvocationSections(route: *const CommandRoute, line: string)
    {
        let info    = ref route.info
        let target  = unwrap route.target
        let state   = target.sendComputeCommandStateEvent(info.name)
        let section = .results.addSection(strings().lens_CommandLine)
        section.note       = info.argumentHelp
        section.invocation = true

        // The first token is the name; a quote left open makes the line unusable as typed.
        var tokens:  Array!{String}
        var failure: Swag.Error
        catch
        {
            tokens = try CommandLine.tokenize(line)
        } into failure

        var arguments: Array!{String}
        for token, index in tokens where index > 0
        {
            arguments.add(deref token)
        }

        with let entry = section.addEntry(info.title)
        {
            .bindId     = info.name
            .target     = target
            .arguments  = #move arguments
            .answered   = true
            .monoDetail = true
            if state.updatedFields.has(.Icon)
            {
                .glyph = state.icon
            }

            if state.updatedFields.has(.Shortcut)
            {
                .detail = state.shortcut
            }

            // A line that cannot run says why instead of the key that would run its command.
            var reason: string = ""
            if failure.value() != null
            {
                reason = strings().lens_UnclosedQuote
            }
            else if not info.enabled
            {
                reason = info.reason
            }
            else if info.argumentRequired and .arguments.isEmpty()
            {
                reason = strings().lens_NeedsArguments
            }

            if reason.count > 0
            {
                .disabled   = true
                .detail     = reason
                .monoDetail = false
            }
        }

        if info.examples.isEmpty()
        {
            return
        }

        let examples = .results.addSection(strings().lens_Examples)
        examples.invocation = true
        for example, index in info.examples where index < ExampleCount
        {
            with let entry = examples.addEntry(commandLineText(info.name, example.arguments.toSlice()))
            {
                .bindId    = info.name
                .target    = target
                .arguments = example.arguments
                .monoTitle = true
                .answered  = true
                .disabled  = not info.enabled
            }
        }
    }

    // Adds the command lines run last whose command the window still offers.
    mtd addHistorySection()
    {
        if .history.isEmpty()
        {
            return
        }

        let routes = .commandRoutes("", examples: false)
        var section: maybe *Section
        for line in .history
        {
            // Every line of the history was written by the lens, which can read it back.
            let tokens = assume CommandLine.tokenize(deref line)
            for route in routes where route.info.name == tokens[0]
            {
                if not section
                {
                    section = .results.addSection(strings().lens_Recent)
                    section.invocation = true
                }

                var arguments: Array!{String}
                for token, index in tokens where index > 0
                {
                    arguments.add(deref token)
                }

                with let entry = section.addEntry(deref line)
                {
                    .bindId    = route.info.name
                    .target    = route.target
                    .arguments = #move arguments
                    .monoTitle = true
                    .answered  = true
                    .disabled  = not route.info.enabled
                }

                break
            }
        }
    }

    // Keeps the command line of `entry` first in the history, closes the lens unless `keepOpen`,
    // then runs the line through [[Gui.Lens.View.runCommand]].
    mtd runInvocation(entry: *const Entry, keepOpen: bool)
    {
        let name: String = entry.bindId
        let values       = entry.arguments
        let arguments    = CommandLine.argumentViews(values.toSlice())
        .rememberLine(commandLineText(name, values.toSlice()))
        if not keepOpen
        {
            .close()
        }

        // A line is offered only while its command runs, so an outcome other than queued has
        // nothing left to show.
        discard catch .runCommand(name, arguments.toSlice())
        if keepOpen
        {
            .refresh()
        }
    }

    // Keeps `line` first among the command lines run last.
    mtd rememberLine(line: string)
    {
        for i in .history.count where .history[i] == line
        {
            .history.removeAtOrdered(i)
            break
        }

        .history.insertAt(0, line)
        if .history.count > HistoryCount
        {
            .history.removeBack()
        }
    }

    // Returns the query `Tab` writes for the chosen row: `>`, its command and its arguments, or
    // nothing when the row names no command.
    mtd chosenCompletion()->String
    {
        var result: #returntype
        if .results.prefix != .Action
        {
            return result
        }

        let entry = .chosenEntry()
        if not entry
        {
            return result
        }

        let id = entry.commandId()
        if not id or not isStableName(id)
        {
            return result
        }

        result.append(prefixText(.Action))
        result.append(commandLineText(id, entry.arguments.toSlice()))
        if entry.arguments.isEmpty()
        {
            result.append(' '_u8)
        }

        return result
    }

    // Reports whether `Tab` would change the query, writing the chosen command into it.
    mtd chosenIsCompletable()->bool
    {
        let completion = .chosenCompletion()
        return not completion.isEmpty() and Latin1.trim(completion) != Latin1.trim(.input.text())
    }

    // Writes the chosen command and its arguments into the input, to be completed, and reports
    // whether there was one to write.
    mtd completeCommandLine()->bool
    {
        if not .chosenIsCompletable()
        {
            return false
        }

        .setQuery(.chosenCompletion())
        return true
    }
}
