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

// Registers live command targets into the catalog the lens builds each time it lists or runs commands.
//
// A source adds the targets it owns, such as the views of an open document, with
// [[Core.Commands.Catalog.add]]. Their bindings borrow state that must outlive the catalog, which
// the lens drops once the listing or the run is over.
public alias CatalogSource = func||(catalog: *Commands.Catalog) fail

// What [[Gui.Lens.View.runCommand]] did with a command.
public enum CommandStatus
{
    Queued               // Posted to the window that owns it, with its argument tokens.
    Completed            // Run at once on the module target that owns it; its result went to the receiver.
    Disabled             // Declined by its owner now; the outcome carries the reason.
    ArgumentRequired     // Left unrun for want of argument tokens; the outcome carries the argument help.
    Unavailable          // Neither a command of the active window nor one of a registered target.
}

// The answer of [[Gui.Lens.View.runCommand]]: what became of the command, and why.
public struct CommandOutcome
{
    public
    {
        status: CommandStatus     // Whether the command ran or was queued and, if not, why.
        target: String            // Target that owns the command: [[Gui.Lens.ApplicationTarget]] or a module target; empty when unavailable.
        reason: String            // Reason a disabled command gives, or the argument help of one missing its arguments.
    }
}

// The most command lines the lens keeps, and the most examples it shows for one command.
private const HistoryCount = 8
private const ExampleCount = 8

struct CommandRoute
{
    info:      CommandInfo
    target:    maybe *Wnd
    rowTitles: Array!{String}     // Titles of the contextual rows that run the command, as a search lists them.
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
    func add(routes: *Array!{CommandRoute}, name: string, target: *Wnd, example: [..] const String = [], rowTitle: string = "", rowDisabled = false, helpers: [..] const CommandHelpResolver = [])
    {
        if not name.count
        {
            return
        }

        for ref route in deref routes where route.info.name == name
        {
            route.info.addExample(example)
            route.addRowTitle(rowTitle)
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
        for resolve in helpers where description.isEmpty()
        {
            description = resolve(name)
        }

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
        var route = CommandRoute{info: #move info, target: target}
        route.addRowTitle(rowTitle)
        routes.add(#move route)
    }

    mtd addRowTitle(rowTitle: string)
    {
        if not rowTitle.count or .rowTitles.count >= 64
        {
            return
        }

        for known in .rowTitles where known.toString() == rowTitle
        {
            return
        }

        .rowTitles.add(String.from(rowTitle))
    }
}

private func addRoutes(catalog: *Commands.Catalog, routes: [..] const CommandRoute, queued: bool) fail
{
    var bindings: Array!{Commands.Binding}
    bindings.reserve(routes.count)
    var wording: Array!{String}     // Owns the wording of the commands that supplied none, until the catalog copies it.
    wording.reserve(routes.count * 2)
    for ref route in routes
    {
        let target = unwrap route.target
        let name   = route.info.name.toString()

        // A window command that says nothing of itself still runs: the catalog needs a purpose and
        // the help of the arguments, so the bridge words them plainly. The audit tests of the
        // applications read [[Gui.Lens.CommandInfo]], which keeps the gap visible.
        var description  = route.info.description.toString()
        var argumentHelp = route.info.argumentHelp.toString()
        if description == route.info.title.toString()
        {
            wording.add(Format.toString("Runs the command %.", route.info.title))
            description = wording[wording.count - 1].toString()
        }

        if route.info.argumentRequired and argumentHelp.count == 0
        {
            argumentHelp = "Pass the arguments of the command as tokens."
        }

        let spec = Commands.Spec{name: name, title: route.info.title, description: description,
                                 argumentHelp: argumentHelp, argumentRequired: route.info.argumentRequired}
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

    // Registers a source of live command targets, such as the views of the open document.
    //
    // The lens lists their commands with its own, in its search, its command line and MCP
    // discovery, and runs them by name. Sources register in the order they were added; a name owned
    // by several targets runs on the first one that registered it.
    mtd addCatalogSource(source: CatalogSource)
    {
        .catalogSources.add(source)
    }

    // Returns a catalog of the targets every catalog source registers now.
    //
    // The catalog borrows what the sources registered: use it on the GUI thread, before the
    // targets change. Fails when a source fails to register its targets.
    mtd moduleCatalog()->Commands.Catalog fail
    {
        var result: #returntype
        for source in .catalogSources
        {
            try source(ref result)
        }

        return result
    }

    // Lists commands for MCP, with stable names and current lens and window help.
    //
    // `input` is a JSON object with optional `query` and `target` strings. Set `examples` to
    // false when contextual arguments might disclose private identifiers. The commands of the
    // catalog sources are listed under their own targets. The lens stays closed.
    mtd listMcpCommands(input: string, examples = true)->String fail
    {
        let request = try Mcp.decode!{CommandQuery}(input)
        defer Memory.delete(request)

        let query   = Query.create(request.query)
        var catalog = try .moduleCatalog()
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
    // Without a target, the name is resolved as [[Gui.Lens.View.runCommand]] resolves it. A command
    // of the active window is queued and answers with its queue status. A command of a catalog
    // source, named alone or with its explicit target, runs at once and answers with its result
    // record encoded as JSON, or an empty JSON object when it sends none.
    mtd runMcpCommand(input: string)->String fail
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

        // An explicit module target answers as a name alone does: a refusal is a status, not an error.
        let target    = request.target == ApplicationTarget ? "" : request.target.toString()
        let arguments = CommandLine.argumentViews(request.arguments.toSlice())
        var result    = String.from("{}")
        let outcome   = try .runTargetCommand(target, request.name, arguments.toSlice(), func|ref result|(value) fail { result = try Mcp.encodeResult(value) })
        var status: string
        switch outcome.status
        {
        case .Completed:        return result
        case .Queued:           status = "queued"
        case .Disabled:         status = "disabled"
        case .ArgumentRequired: status = "argument_required"
        case .Unavailable:      status = "unavailable"
        }

        return try Mcp.encode(CommandReply{name: request.name, status: status, reason: outcome.reason})
    }

    // Runs the command `name` with the argument tokens `arguments`.
    //
    // This is the route of every command run by name: MCP `run_command` and the command line of
    // the lens take it, and so does a console of an application. The command is looked for first
    // among those of the active window, the actions of the lens sources included, then among the
    // targets of the catalog sources, and checked against the state its owner reports now.
    //
    // A command of the window is posted to it with the tokens, as a key or a menu posts it, and
    // handled once the current event returns. A command of a catalog target runs at once and sends
    // its typed result, if any, to `receive`. A disabled command, or one that needs arguments and
    // has none, is left unrun.
    //
    // Fails when the command cannot be queued, or when a catalog source, the command or
    // `receive` reports an error. An error from `receive` can come after the command has run.
    mtd runCommand(name: string, arguments: [..] const string, receive: maybe Commands.Receive = null)->CommandOutcome fail
    {
        let routes = .commandRoutes("", examples: false)
        for route, index in routes where route.info.name == name
        {
            if not route.info.enabled
            {
                return CommandOutcome{.Disabled, ApplicationTarget, route.info.reason}
            }

            if route.info.argumentRequired and arguments.count == 0
            {
                return CommandOutcome{.ArgumentRequired, ApplicationTarget, route.info.argumentHelp}
            }

            var catalog: Commands.Catalog
            try addRoutes(ref catalog, routes[index until index + 1], queued: true)
            try catalog.run(ApplicationTarget, name, arguments)
            return CommandOutcome{.Queued, ApplicationTarget}
        }

        let catalog = try .moduleCatalog()
        for entry in catalog.entries() where entry.spec.name == name
        {
            return try runCatalogCommand(ref catalog, entry, arguments, receive)
        }

        return CommandOutcome{.Unavailable}
    }

    // Returns what the lens knows of each command of the active window and of the catalog targets,
    // once each: its title, its description and the help of its arguments.
    //
    // A test of an application checks that every command says what it is for.
    mtd commandInfos()->Array!{CommandInfo}
    {
        var result: #returntype
        let routes = .commandRoutes("", examples: false)
        for route in routes
        {
            result.add(route.info)
        }

        let catalog = catch .moduleCatalog() orelse Commands.Catalog{}
        for entry in catalog.entries()
        {
            var known = false
            for info in result where info.name == entry.spec.name
            {
                known = true
                break
            }

            if not known
            {
                result.add(CommandInfo{name: entry.spec.name, target: entry.target, targetLabel: entry.label, title: entry.spec.title,
                                       description: entry.spec.description, argumentHelp: entry.spec.argumentHelp,
                                       argumentRequired: entry.spec.argumentRequired, enabled: not entry.disabled, reason: entry.reason})
            }
        }

        return result
    }

    // Returns the stable names of the commands of the active window and of the catalog targets,
    // which the console of the lens reads, once each.
    //
    // A test of an application hands them to [[Gui.Lens.HandleReport.audit]].
    mtd commandNames()->Array!{String}
    {
        var result: #returntype
        let routes = .commandRoutes("", examples: false)
        for route in routes
        {
            result.add(route.info.name)
        }

        let catalog = catch .moduleCatalog() orelse Commands.Catalog{}
        for entry in catalog.entries()
        {
            var known = false
            for name in result where name == entry.spec.name
            {
                known = true
                break
            }

            if not known
            {
                result.add(String.from(entry.spec.name))
            }
        }

        return result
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

        appendCommandRows(ref result, ref rows, owner, examples, .helpers.toSlice())
        if query.count
        {
            for source in .sources where source.prefix == .File or source.prefix == .Line
            {
                rows.reset(query, source.prefix, collectingCommands: true)
                source.provide(ref rows)
                appendCommandRows(ref result, ref rows, owner, examples, .helpers.toSlice())
            }
        }

        for ref command in .commands
        {
            CommandRoute.add(ref result, command.commandId, owner, helpers: .helpers.toSlice())
        }

        return result
    }
}

private func appendCommandRows(routes: *Array!{CommandRoute}, rows: *const Results, owner: *Wnd, examples: bool, helpers: [..] const CommandHelpResolver)
{
    for section in rows.sections
    {
        for ref entry in section!.entries
        {
            let name = entry.commandId() orelse entry.bindId.toString()
            let example: [..] const String = examples ? entry.arguments.toSlice() : []
            CommandRoute.add(routes, name, entry.target orelse owner, example, entry.title, entry.disabled, helpers)
        }
    }
}

// Runs `entry` of `catalog`, a command of a module target, unless its target declines it now.
private func runCatalogCommand(catalog: *const Commands.Catalog, entry: *const Commands.Entry, arguments: [..] const string, receive: maybe Commands.Receive)->CommandOutcome fail
{
    if entry.disabled
    {
        return CommandOutcome{.Disabled, entry.target, entry.reason}
    }

    if entry.spec.argumentRequired and arguments.count == 0
    {
        return CommandOutcome{.ArgumentRequired, entry.target, entry.spec.argumentHelp}
    }

    try catalog.run(entry.target, entry.spec.name, arguments, receive)
    return CommandOutcome{.Completed, entry.target}
}

// Writes the JSON object `json` that a command answered as `key: value` pairs a reader can scan,
// without its braces and quotes. An empty object writes nothing.
func readableRecord(json: string)->String
{
    var result:   #returntype
    var inString: bool
    var escaped:  bool
    var depth:    s32
    for c in json
    {
        if inString
        {
            if escaped
            {
                result.append(c)
                escaped = false
            }
            else if c == '\\'
            {
                escaped = true
            }
            else if c == '"'
            {
                inString = false
            }
            else
            {
                result.append(c)
            }

            continue
        }

        switch c
        {
        case '"':
            inString = true

        case ' ', '\t', '\r', '\n':
            break

        case ':':
            result.append(": ")

        case ',':
            result.append(", ")

        case '{', '[':
            depth += 1
            if depth > 1
            {
                result.append(c)
            }

        case '}', ']':
            if depth > 1
            {
                result.append(c)
            }

            depth -= 1

        default:
            result.append(c)
        }
    }

    return result
}

// Reports whether `token` names an option rather than a value: a dash, then a letter.
private func isOptionToken(token: string)->bool => token.count >= 2 and token[0] == '-' and not Latin1.isDigit(token[1]) and token[1] != '.'

// Returns the name an option token spells, without its dashes or an attached value.
private func optionName(token: string)->string
{
    var start = 0_u64
    while start < token.count and token[start] == '-'
    {
        start += 1
    }

    var end = start
    while end < token.count and token[end] != '=' and token[end] != ':'
    {
        end += 1
    }

    return token[start until end]
}

// Returns the option of `options` that the option token `token` designates, if any.
private func findOption(options: [..] const CommandLine.Option, token: string)->maybe *const CommandLine.Option
{
    let name = optionName(token)
    for ref option in options where CommandLine.isSameName(option.name, name)
    {
        return option
    }

    return null
}

// Reports whether the tokens `arguments` already give the option `name`.
private func givesOption(arguments: [..] const String, name: string)->bool
{
    for argument in arguments where isOptionToken(argument.toString()) and CommandLine.isSameName(name, optionName(argument.toString()))
    {
        return true
    }

    return false
}

// Returns the first option token of `arguments` that designates no option of `type`, if any.
private func unknownOption(arguments: [..] const String, type: typeinfo)->maybe string
{
    if not Reflection.isStruct(type)
    {
        return null
    }

    let typeStruct = assume cast(*const Swag.TypeInfoStruct, type)
    for argument in arguments where isOptionToken(argument.toString())
    {
        if not CommandLine.getField(typeStruct, optionName(argument.toString())).field
        {
            return argument.toString()
        }
    }

    return null
}

// Returns the first value of `arguments` that the option before it cannot take, read by the type
// of its field in `type`, if any. A text or a list takes any value.
private func invalidValue(arguments: [..] const String, type: typeinfo)->maybe string
{
    if not Reflection.isStruct(type)
    {
        return null
    }

    let typeStruct = assume cast(*const Swag.TypeInfoStruct, type)
    for argument, index in arguments where isOptionToken(argument.toString())
    {
        let token     = argument.toString()
        let field     = CommandLine.getField(typeStruct, optionName(token)).field
        let valueType = field?.pointedType()
        if not valueType or valueType == #typeof(Core.String) or Reflection.isDynamicArray(valueType)
        {
            continue
        }

        // The value is attached to the option, or is the next token; a bool may go without one.
        let name          = optionName(token)
        let start         = Slice.findLinear(token, name[0]) + name.count
        var value: string = ""
        if start < token.count
        {
            value = token[start + 1 to]
        }
        else if index + 1 < arguments.count and not isOptionToken(arguments[index + 1].toString())
        {
            value = arguments[index + 1].toString()
        }
        else
        {
            continue
        }

        var scratch: [4] u64
        var remaining = value
        catch
        {
            remaining = try StrConv.parseValue(ref scratch, valueType, value)
        }
        {
            return value
        }

        if remaining.count
        {
            return value
        }
    }

    return null
}

// Writes the command `name` and its argument tokens as one command line.
func commandLineText(name: string, arguments: [..] const String)->String
{
    var words: Array!{string}
    words.add(name)
    words.add(CommandLine.argumentViews(arguments).toSlice())
    return CommandLine.join(words.toSlice())
}

// Writes the help the lens shows under a command line: what the command is for, then what its
// arguments take. A description that only repeats the title says nothing more, and is left out.
private func helpText(title, description, argumentHelp: string)->String
{
    var result: String
    if description.count and description != title
    {
        result.append(NoteAbout)
        result.append(description)
    }

    if argumentHelp.count
    {
        if not result.isEmpty()
        {
            result.append('\n'_u8)
        }

        result.append(NoteArguments)
        result.append(argumentHelp)
    }

    return result
}

// Reports whether `word` can be the stable name of a command, which has dot-separated segments.
func isStableName(word: string)->bool => Utf8.contains(word, '.'_u8)

// The command line of the lens: `>`, the name of a command, and its argument tokens.
impl View
{
    // Shows `line`, typed after `>`, as a command line when its first words name a command of the
    // window or of a catalog target, and reports whether it did.
    //
    // The words name a command by its stable name or by any shorter handle that cannot mean
    // another command, as [[Gui.Lens.NameResolution]] reads them, but a handle alone stays a search. The commands of the window answer
    // before those of the catalog targets. The line shown, and the one the history keeps, spell the
    // stable name. Words that name no command, or two commands equally well, stay a search.
    mtd addCommandLine(line: string)->bool
    {
        let typed = Latin1.trim(line)
        if typed.count == 0
        {
            return false
        }

        let routes  = .commandRoutes(typed, examples: true)
        let catalog = catch .moduleCatalog() orelse Commands.Catalog{}
        let entries = catalog.entries()
        var names: Array!{string}
        for route in routes
        {
            names.add(route.info.name.toString())
        }

        var resolved = NameResolution.resolve(typed, names.toSlice())
        if resolved.status == .None
        {
            names.clear()
            for entry in entries
            {
                names.add(entry.spec.name.toString())
            }

            resolved = NameResolution.resolve(typed, names.toSlice())
        }

        if resolved.status != .Found
        {
            return false
        }

        // A handle alone is a search, which lists the commands it may mean with their shortcuts;
        // it becomes a command line once the stable name is typed, a space follows it or arguments do.
        let ended = line[line.count - 1] == ' ' or line[line.count - 1] == '\t'
        if resolved.rest.count == 0 and not ended and resolved.name != typed
        {
            return false
        }

        // Words that spell the title of a command are a search for it, not a handle and arguments:
        // "Wrap Lines" finds the command titled so.
        if resolved.rest.count > 0 and resolved.name != typed
        {
            let query = Query.create(typed)
            for route in routes
            {
                if match(query, route.info.title.toString()).score >= ClearMatchScore
                {
                    return false
                }

                for title in route.rowTitles where match(query, title.toString()).score >= ClearMatchScore
                {
                    return false
                }
            }

            for entry in entries where match(query, entry.spec.title.toString()).score >= ClearMatchScore
            {
                return false
            }
        }

        // The line as the stable name spells it, whatever the handle typed.
        let name    = resolved.name
        var spelled = String.from(name)
        if resolved.rest.count
        {
            spelled.append(" ")
            spelled.append(resolved.rest)
        }

        for route in routes where route.info.name == name
        {
            .addWindowInvocation(route, spelled.toString())
            return true
        }

        for entry in entries where entry.spec.name == name
        {
            // The words after the name are read as the options of the command, and spelled as such.
            var line = spelled
            var problem: String
            var hint:    String
            if let type = entry.spec.argumentType
            {
                var typedTokens: Array!{String}
                var unclosed = false
                catch
                {
                    typedTokens = try CommandLine.tokenize(resolved.rest)
                }
                {
                    unclosed = true
                }

                if not unclosed
                {
                    let normalized = ArgumentResolution.resolve(typedTokens.toSlice(), type)
                    line    = commandLineText(name, normalized.tokens.toSlice())
                    problem = normalized.problem
                    hint    = normalized.hint
                }
            }

            // Under the help: the stable line a line typed in the dialect stands for, then the options
            // it can still be given.
            var shown = String.from(line)
            if line.toString() == typed
            {
                shown.clear()
            }

            if not hint.isEmpty()
            {
                if not shown.isEmpty()
                {
                    shown.append("\n")
                }

                shown.append(hint)
            }

            let row = .addInvocation(line.toString(), entry.spec.title, helpText(entry.spec.title, entry.spec.description, entry.spec.argumentHelp).toString(), entry.spec.argumentRequired, entry.disabled, entry.reason, shown.toString())
            with row
            {
                .bindId        = entry.spec.name
                .catalogTarget = entry.target
                if not problem.isEmpty()
                {
                    .disabled = true
                    .detail   = Format.toString(strings().lens_AmbiguousOption, problem.toString())
                }
                else if let type = entry.spec.argumentType where not .disabled
                {
                    if let unknown = unknownOption(.arguments.toSlice(), type)
                    {
                        .disabled = true
                        .detail   = Format.toString(strings().lens_UnknownOption, unknown)
                    }
                    else if let invalid = invalidValue(.arguments.toSlice(), type)
                    {
                        .disabled = true
                        .detail   = Format.toString(strings().lens_InvalidValue, invalid)
                    }
                }
            }

            if let type = entry.spec.argumentType
            {
                .addOptionCompletions(row, type, ended)
            }

            return true
        }

        return false
    }

    // Adds what the line of `row` can go on with, read from `type`, the struct its command parses
    // its tokens into: the options that match the option being typed, or the values an enum or a
    // bool option takes after its name, or every option not given yet once a value ends the line.
    mtd addOptionCompletions(row: *const Entry, type: typeinfo, ended: bool)
    {
        let arguments = row.arguments.toSlice()
        let options   = CommandLine.options(type)
        let count     = arguments.count
        let last      = count ? arguments[count - 1].toString() : ""

        // The option whose value is being typed, and how much of the value is typed.
        var valueOf: maybe *const CommandLine.Option
        var partial: string = ""
        var replace         = false
        if count and ended and isOptionToken(last)
        {
            valueOf = findOption(options.toSlice(), last)
        }
        else if count >= 2 and
                not ended and
                not isOptionToken(last) and
                isOptionToken(arguments[count - 2].toString())
        {
            valueOf = findOption(options.toSlice(), arguments[count - 2].toString())
            partial = last
            replace = true
        }

        if valueOf and (Reflection.isEnum(valueOf.type) or Reflection.isBool(valueOf.type))
        {
            let values = CommandLine.valueHelp(valueOf.type)
            var section: maybe *Section
            for value in Tokenize.split(values.toString(), '|'_u8)
            {
                if not Utf8.startsWith(value, partial, .Latin1NoCase) or value.count == partial.count
                {
                    continue
                }

                if not section
                {
                    section = .results.addSection(strings().lens_Values)
                    section.invocation = true
                }

                with let entry = section.addEntry(value)
                {
                    .bindId        = row.bindId
                    .catalogTarget = row.catalogTarget
                    .monoTitle     = true
                    .answered      = true
                    .arguments     = row.arguments
                    if replace
                    {
                        .arguments.removeBack()
                    }

                    .arguments.add(String.from(value))
                }
            }

            return
        }

        // An option is being named, or the line waits for one.
        // An option given with its value attached is complete: the line waits for the next one.
        let attached = count and isOptionToken(last) and (Utf8.contains(last, '='_u8) or Utf8.contains(last, ':'_u8))
        let naming   = count and not ended and not attached and isOptionToken(last)
        if not naming and not ended and not attached and count
        {
            return
        }

        let typedName = naming ? optionName(last) : ""
        var section: maybe *Section
        for ref option in options
        {
            if naming
            {
                if not match(typedName, option.name).matched or CommandLine.isSameName(option.name, typedName)
                {
                    continue
                }
            }
            else if givesOption(arguments, option.name)
            {
                continue
            }

            if not section
            {
                section = .results.addSection(strings().lens_Options)
                section.invocation = true
            }

            var spelled = String.from("--")
            spelled.append(option.name)
            with let entry = section.addEntry(spelled)
            {
                .bindId          = row.bindId
                .catalogTarget   = row.catalogTarget
                .monoTitle       = true
                .monoDetail      = true
                .detail          = CommandLine.valueHelp(option.type)
                .answered        = true
                .completesOption = true
                .arguments       = row.arguments
                if naming
                {
                    .arguments.removeBack()
                }

                .arguments.add(#move spelled)
            }
        }
    }

    // Adds the section of the command line `line`, titled `title` with `help` under its label, and
    // returns its row, which holds the argument tokens.
    //
    // The row cannot be chosen, and says why, when a quote is left open, when the owner of the
    // command declines it for `reason`, or when it needs arguments and has none.
    mtd addInvocation(line, title, help: string, argumentRequired, declined: bool, reason: string, hint = "")->*Entry
    {
        let section      = .results.addSection(strings().lens_CommandLine)
        var note: String = help
        if hint.count
        {
            if not note.isEmpty()
            {
                note.append("\n")
            }

            note.append(NoteCommand)
            note.append(hint)
        }

        section.note       = note
        section.invocation = true

        // The first token is the name; a quote left open makes the line unusable as typed.
        var tokens:  Array!{String}
        var failure: Swag.Error
        catch
        {
            tokens = try CommandLine.tokenize(line)
        } into failure

        let result = section.addEntry(title)
        for token, index in tokens where index > 0
        {
            result.arguments.add(deref token)
        }

        result.answered = true
        var why: string = ""
        if failure.value() != null
        {
            why = strings().lens_UnclosedQuote
        }
        else if declined
        {
            why = reason
        }
        else if argumentRequired and result.arguments.isEmpty()
        {
            why = strings().lens_NeedsArguments
        }

        if why.count > 0
        {
            result.disabled = true
            result.detail   = why
        }

        return result
    }

    // Adds the command line `line` that `route` runs on a window, then the examples of its command.
    mtd addWindowInvocation(route: *const CommandRoute, line: string)
    {
        let info       = ref route.info
        let target     = unwrap route.target
        let state      = target.sendComputeCommandStateEvent(info.name)
        with let entry = .addInvocation(line, info.title, helpText(info.title, info.description, info.argumentHelp).toString(), info.argumentRequired, not info.enabled, info.reason)
        {
            .bindId = info.name
            .target = target
            if state.updatedFields.has(.Icon)
            {
                .glyph = state.icon
            }

            // A line that cannot run says why instead of the key that would run its command.
            if not .disabled and state.updatedFields.has(.Shortcut)
            {
                .detail     = state.shortcut
                .monoDetail = true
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

    // Adds the commands of the catalog targets the query answers, one section per target, after
    // the commands of the window.
    //
    // A command the window already lists is left out: its row there carries its glyph and shortcut.
    mtd addCatalogSections()
    {
        if .catalogSources.isEmpty()
        {
            return
        }

        let catalog         = catch .moduleCatalog() { return; }
        let entries         = catalog.entries()
        var section: maybe *Section
        var owner:   string = ""
        for entry in entries where not .listsCommand(entry.spec.name)
        {
            var found = match(.results.folded, entry.spec.title, tolerateTypos: true)
            if not found.matched
            {
                if not match(.results.folded, entry.spec.name).matched
                {
                    continue
                }

                found.matched = true
                found.score   = ClearMatchScore
                found.spans.clear()
            }

            // The commands of one target follow each other in the catalog.
            if not section or owner != entry.target
            {
                owner              = entry.target
                section            = .results.addSection(entry.label.isEmpty() ? strings().lens_Commands : entry.label.toString())
                section.ranked     = true
                section.invocation = true
            }

            with let row = section.addEntry(entry.spec.title, #move found)
            {
                .bindId        = entry.spec.name
                .catalogTarget = entry.target
                .disabled      = entry.disabled
                if let type = entry.spec.argumentType where me.results.prefix == .Action
                {
                    .signature = ArgumentResolution.resolve([], type).hint
                }

                if entry.spec.description.count != 0 and entry.spec.description != entry.spec.title
                {
                    .about = entry.spec.description
                }

                if entry.disabled
                {
                    .detail = entry.reason
                }
            }
        }
    }

    // Reports whether the results already hold a row of the command `name`.
    mtd listsCommand(name: string)->bool
    {
        for section in .results.sections
        {
            for ref entry in section!.entries where entry.bindId == name or entry.commandId() == name
            {
                return true
            }
        }

        return false
    }

    // Adds the command lines run last whose command the window or a catalog target still offers.
    mtd addHistorySection()
    {
        if .history.isEmpty()
        {
            return
        }

        let routes  = .commandRoutes("", examples: false)
        let catalog = catch .moduleCatalog() orelse Commands.Catalog{}
        let entries = catalog.entries()
        var section: maybe *Section
        for line in .history
        {
            // Every line of the history was written by the lens, which can read it back.
            let tokens = assume CommandLine.tokenize(deref line)
            var window: maybe *const CommandRoute
            var module: maybe *const Commands.Entry
            for route in routes where route.info.name == tokens[0]
            {
                window = route
                break
            }

            for entry in entries where not window and entry.spec.name == tokens[0]
            {
                module = entry
                break
            }

            if not window and not module
            {
                continue
            }

            if not section
            {
                section = .results.addSection(strings().lens_Recent)
                section.invocation = true
            }

            with let entry = section.addEntry(deref line)
            {
                .bindId    = tokens[0]
                .monoTitle = true
                .answered  = true
                for token, index in tokens where index > 0
                {
                    .arguments.add(deref token)
                }

                if window
                {
                    .target   = window.target
                    .disabled = not window.info.enabled
                }
                else if module
                {
                    .catalogTarget = module.target
                    .disabled      = module.disabled
                }
            }
        }
    }

    // Runs the command line of `entry`, keeps it first in the history and closes the lens unless
    // `keepOpen`.
    //
    // A command that needs arguments and has none is not run: its name is written after `>`, for
    // the arguments to be typed. A command of a catalog target runs at once and a toast shows the
    // line with its result, or with the reason or error that stopped it. A command of the window
    // shows its own effect once it is handled.
    mtd runInvocation(entry: *const Entry, keepOpen: bool)
    {
        let name:   String = entry.bindId
        let target: String = entry.catalogTarget
        let values         = entry.arguments
        let arguments      = CommandLine.argumentViews(values.toSlice())
        let line           = commandLineText(name, values.toSlice())

        var result:  String
        var outcome: CommandOutcome
        var failure: Swag.Error
        let receive: Commands.Receive = func|ref result|(value) fail { result = try Mcp.encodeResult(value) }
        catch
        {
            outcome = try .runTargetCommand(target, name, arguments.toSlice(), receive)
        } into failure

        if failure.value() == null and outcome.status == .ArgumentRequired
        {
            var query = String.from(prefixText(.Action))
            query.append(line)
            query.append(' '_u8)
            .setQuery(query)
            return
        }

        .rememberLine(line)
        if not keepOpen
        {
            .close()
        }

        if let error = failure.value()
        {
            .showResult(line, Errors.message(error), .Failure)
        }
        else
        {
            switch outcome.status
            {
            case .Completed:   .showResult(line, readableRecord(result), .Done)
            case .Disabled:    .showResult(line, outcome.reason, .Failure)
            case .Unavailable: .showResult(line, strings().lens_CommandUnavailable, .Failure)
            default:           break
            }
        }

        if keepOpen
        {
            .refresh()
        }
    }

    // Runs `name` on the catalog target `target`, or resolves it as [[Gui.Lens.View.runCommand]]
    // does when `target` is empty.
    mtd runTargetCommand(target, name: string, arguments: [..] const string, receive: Commands.Receive)->CommandOutcome fail
    {
        if target.count == 0
        {
            return try .runCommand(name, arguments, receive)
        }

        let catalog = try .moduleCatalog()
        let entries = catalog.entries(target)
        for entry in entries where entry.spec.name == name
        {
            return try runCatalogCommand(ref catalog, entry, arguments, receive)
        }

        return CommandOutcome{.Unavailable}
    }

    // Shows the command line `line` that ran in a toast, with its result or its error as `detail`.
    mtd showResult(line, detail: string, tone: ToastTone)
    {
        if not .resultToast
        {
            .resultToast = Toast.create(unwrap .parent)
        }

        .resultToast.show(line, detail, tone)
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
        let entry = .chosenEntry()
        return entry ? .completionOf(entry) : String{}
    }

    // Returns the query `Tab` writes for `entry`, as [[Gui.Lens.View.chosenCompletion]] does.
    mtd completionOf(entry: *const Entry)->String
    {
        var result: #returntype
        if .results.prefix != .Action
        {
            return result
        }

        var id: maybe WndId = entry.commandId()
        if not id and not entry.bindId.isEmpty()
        {
            id = entry.bindId.toString()
        }

        if not id or not isStableName(id)
        {
            return result
        }

        result.append(prefixText(.Action))
        result.append(commandLineText(id, entry.arguments.toSlice()))
        if entry.arguments.isEmpty() or entry.completesOption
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

    // Writes into the input what `Tab` completes, and reports whether it wrote anything.
    //
    // From a search, the first `Tab` writes the longest prefix the stable names of the commands
    // listed share, when it goes further than what is typed, else the chosen command; the next ones
    // go through the commands listed, as the menu of a shell does. From a command line, it writes
    // the chosen row, or else the first option or value the line can go on with.
    mtd completeCommandLine()->bool
    {
        if .results.prefix != .Action
        {
            return false
        }

        if not .tabCycle.isEmpty() and .tabWritten.toString() == .input.text()
        {
            .tabAt = (.tabAt + 1) % .tabCycle.count
            .writeCompletion(.tabCycle[.tabAt])
            return true
        }

        .tabCycle.clear()
        if not .showsCommandLine()
        {
            return .completeSearch()
        }

        if .chosenIsCompletable()
        {
            .setQuery(.chosenCompletion())
            return true
        }

        for section in .results.sections where section!.invocation and (section.label == strings().lens_Options or section.label == strings().lens_Values)
        {
            for ref entry in section.entries
            {
                let completion = .completionOf(entry)
                if not completion.isEmpty() and Latin1.trim(completion.toString()) != Latin1.trim(.input.text())
                {
                    .setQuery(completion)
                    return true
                }
            }
        }

        return false
    }

    // Completes a search of commands: see [[Gui.Lens.View.completeCommandLine]].
    mtd completeSearch()->bool
    {
        var ids: Array!{String}
        var chosen = 0_u64
        for row, index in .rows where row.entry < NoteRow
        {
            let entry      = ref row.section.entries[row.entry]
            let completion = .completionOf(entry)
            if completion.isEmpty()
            {
                continue
            }

            var known = false
            for other in .tabCycle where other == completion
            {
                known = true
            }

            if known
            {
                continue
            }

            if index == .chosen
            {
                chosen = .tabCycle.count
            }

            .tabCycle.add(completion)
            ids.add(String.from(entry.commandId() orelse entry.bindId.toString()))
        }

        if .tabCycle.isEmpty()
        {
            return false
        }

        // Several commands: what they all start with, when that goes further than what is typed.
        if .tabCycle.count > 1
        {
            var common = ids[0].toString()
            for id in ids
            {
                var n = 0_u64
                while n < common.count and n < id.count and common[n] == id.toString()[n]
                {
                    n += 1
                }

                common = common[0 until n]
            }

            let typed = Latin1.trim(.input.text()[1 to])
            if common.count > typed.count and Utf8.startsWith(common, typed, .Latin1NoCase)
            {
                var text = String.from(prefixText(.Action))
                text.append(common)
                .tabAt = (chosen + .tabCycle.count - 1) % .tabCycle.count
                .writeCompletion(text)
                return true
            }
        }

        .tabAt = chosen
        .writeCompletion(.tabCycle[chosen])
        if .tabCycle.count == 1
        {
            .tabCycle.clear()
        }

        return true
    }

    // Reports whether the results hold the command line of the query, rather than a search.
    mtd showsCommandLine()->bool
    {
        for section in .results.sections where section!.invocation and section.label == strings().lens_CommandLine
        {
            return true
        }

        return false
    }

    // Writes `text` into the input and remembers it, to tell a repeated `Tab` from an edit.
    mtd writeCompletion(text: String)
    {
        .tabWritten = text
        .setQuery(text)
    }
}
