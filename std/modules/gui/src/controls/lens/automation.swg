#global namespace Lens

using Core

// MCP input schema for listing the current GUI commands.
public const ListCommandSchema = #raw """{"type":"object","properties":{"query":{"type":"string"},"target":{"type":"string"}},"additionalProperties":false}"""

// MCP input schema for calling a GUI command by its stable identifier.
public const RunCommandSchema = #raw """{"type":"object","properties":{"name":{"type":"string"},"target":{"type":"string"},"arguments":{"type":"object","description":"The value of each argument by its name, as list_commands describes them."}},"required":["name"],"additionalProperties":false}"""

// A contextual example of arguments for a GUI command.
public struct CommandExample
{
    public arguments: Array!{String}     // Argument tokens, each `name: value`.
}

// The stable name, state, and usage of a GUI command in the current window.
public struct CommandInfo
{
    public
    {
        name:             String                            // Identifier accepted by command dispatch.
        target:           String                            // Target identifier accepted by command dispatch.
        targetLabel:      String                            // Display name of the target, when supplied.
        title:            String                            // Label shown to the reader.
        description:      String                            // Help for using the command, or its label as a fallback.
        argumentHelp:     String                            // Meaning and format of the command argument tokens.
        arguments:        Array!{Commands.ArgumentInfo}     // Name, type, accepted values and help of each argument, when the owner declares them.
        argumentRequired: bool                              // Whether dispatch needs argument tokens.
        examples:         Array!{CommandExample}            // Sample invocations available in the current context.
        enabled:          bool                              // Whether the current window can accept the command.
        reason:           String                            // Reason the command is disabled, if the action supplies one.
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
    info:         CommandInfo
    #[Swag.View]
    target:       maybe *Wnd
    argumentType: maybe typeinfo     // Struct the argument tokens are parsed into, when the owner declares it.
    rowTitles:    Array!{String}     // Titles of the contextual rows that run the command, as a search lists them.
}

private struct CommandQuery
{
    query:  String
    target: String
}

private struct CommandCall
{
    name:   String
    target: String
}

// A command as MCP lists it: each example is the JSON object `run_command` takes as `arguments`.
private struct ListedCommand
{
    name:             String
    target:           String
    targetLabel:      String
    title:            String
    description:      String
    argumentHelp:     String
    argumentRequired: bool
    arguments:        Array!{Commands.ArgumentInfo}
    examples:         Array!{String}
    enabled:          bool
    reason:           String
}

private struct CommandList
{
    commands: Array!{ListedCommand}
}

// Describes the arguments of a command whose tokens are parsed into `type`, in the words of the reader.
private func argumentInfos(type: maybe typeinfo)->Array!{Commands.ArgumentInfo}
{
    var result = Commands.describeArguments(type)
    for ref info in result
    {
        info.help = Properties.resolveText(info.help)
    }

    return result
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
            arguments: argumentInfos(state.argumentType),
            argumentRequired: state.argumentRequired,
            enabled: not rowDisabled and not state.disabled,
            reason: state.reason}
        info.addExample(example)
        var route = CommandRoute{info: #move info, target: target, argumentType: state.argumentType}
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

        if (route.info.argumentRequired or route.argumentType != null) and argumentHelp.count == 0
        {
            argumentHelp = "Pass each argument as name: value."
        }

        let spec = Commands.Spec{name: name, title: route.info.title, description: description,
                                 argumentHelp: argumentHelp, argumentRequired: route.info.argumentRequired,
                                 argumentType: route.argumentType}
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
        where ends catalog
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
        where ends .catalogSources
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

            var info = ListedCommand{name: spec.name, target: entry.target, targetLabel: entry.label, title: spec.title,
                                     description: spec.description, argumentHelp: spec.argumentHelp,
                                     argumentRequired: spec.argumentRequired, arguments: argumentInfos(spec.argumentType),
                                     enabled: not entry.disabled, reason: entry.reason}
            if entry.target == ApplicationTarget
            {
                for ref route in routes where route.info.name == spec.name
                {
                    for example in route.info.examples
                    {
                        let tokens = CommandLine.argumentViews(example.arguments.toSlice())
                        let object = Commands.argumentsToJson(tokens.toSlice(), spec.argumentType)
                        if not object.isEmpty()
                        {
                            info.examples.add(object)
                        }
                    }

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
        let tokens    = try Mcp.callArguments(input)
        let arguments = CommandLine.argumentViews(tokens.toSlice())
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
                                       arguments: argumentInfos(entry.spec.argumentType),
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
// without its braces and quotes. An empty object writes nothing, and a line feed or another
// control of a text writes a space.
func readableRecord(json: string)->String
{
    var result:   #returntype
    var inString: bool
    var escaped:  bool
    var hexCount: u32     // Digits still to read of an escaped code point.
    var code:     u32
    var depth:    s32
    for c in json
    {
        if inString
        {
            if hexCount
            {
                code     = code * 16 + cast(u32, Latin1.isDigit(c) ? c - '0' : Latin1.toLower(c) - 'a' + 10)
                hexCount -= 1
                if hexCount == 0
                {
                    // The writer escapes only the controls this way
                    result.append(cast(rune, Math.max(code, 32)))
                }
            }
            else if escaped
            {
                escaped = false
                switch c
                {
                case 'n', 'r', 't', 'b', 'f': result.append(' '_u8)
                case 'u':
                    code     = 0
                    hexCount = 4
                default: result.append(c)
                }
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

// Returns the name an argument token gives a value to, or empty when it gives none.
private func optionName(token: string)->string => token[until Commands.nameLength(token)]

// Returns the option of `options` that the argument token `token` gives a value to, if any.
private func findOption(options: [..] const CommandLine.Option, token: string)->maybe *const CommandLine.Option
{
    let name = optionName(token)
    for ref option in options where name.count and CommandLine.isSameName(option.name, name)
    {
        return option
    }

    return null
}

// Returns the option of `type` that ends `arguments` with no value yet, if any.
private func waitingOption(arguments: [..] const String, options: [..] const CommandLine.Option)->maybe *const CommandLine.Option
{
    if arguments.count == 0
    {
        return null
    }

    let last = arguments[arguments.count - 1].toString()
    return Commands.valueOf(last) ? null : findOption(options, last)
}

// Reports whether `word` spells a whole value of the enum or bool `type`.
private func isValueOf(type: typeinfo, word: string)->bool
{
    let values = CommandLine.valueHelp(type)
    for value in Tokenize.split(values.toString(), '|'_u8) where Utf8.compare(value, word, .Latin1NoCase) == 0
    {
        return true
    }

    return false
}

// Returns the first of `arguments` that gives no argument of `type` its value, if any. The tokens
// that follow the first value of a list are values of that list.
private func unknownArgument(arguments: [..] const String, options: [..] const CommandLine.Option)->maybe string
{
    var isInList = false
    for argument in arguments
    {
        let token = argument.toString()
        if let option = findOption(options, token)
        {
            isInList = Reflection.isDynamicArray(option.type)
        }
        else if not isInList
        {
            return token
        }
    }

    return null
}

// Returns the first value of `arguments` that its argument cannot take, or the name of one before
// the last that has none, if any. A text or a list takes any value.
private func invalidValue(arguments: [..] const String, options: [..] const CommandLine.Option)->maybe string
{
    for argument, index in arguments
    {
        let token  = argument.toString()
        let option = findOption(options, token)
        if not option
        {
            continue
        }

        let value = Commands.valueOf(token)
        if not value
        {
            if index + 1 < arguments.count
            {
                return token
            }

            continue
        }

        if option.type == #typeof(Core.String) or Reflection.isDynamicArray(option.type)
        {
            continue
        }

        var scratch: [4] u64
        let remaining = catch StrConv.parseValue(ref scratch, option.type, value) { return value }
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
    var result = String.from(name)
    if arguments.count
    {
        result.append(' '_u8)
        result.append(Commands.join(CommandLine.argumentViews(arguments).toSlice()))
    }

    return result
}

// Writes the help the lens shows under a command line: what the command is for, then what its
// arguments take. A description that only repeats the title says nothing more, and is left out;
// so is the sentence on the arguments when `type` explains each of them.
private func helpText(title, description, argumentHelp: string, type: maybe typeinfo)->String
{
    var result: String
    if description != title
    {
        result.append(description)
    }

    if argumentHelp.count and not explainsOptions(type)
    {
        if not result.isEmpty()
        {
            result.append('\n'_u8)
        }

        result.append(argumentHelp)
    }

    return result
}

// Reports whether the options of `type` say themselves what they take.
private func explainsOptions(type: maybe typeinfo)->bool
{
    if not type
    {
        return false
    }

    for option in CommandLine.options(type) where option.help.count
    {
        return true
    }

    return false
}

// Writes what an option of type `type` takes, in the words of the reader.
private func argumentTypeText(type: typeinfo)->String
{
    if let element = Reflection.dynamicArrayElementType(type)
    {
        var result = argumentTypeText(element)
        result.append(" …")
        return result
    }

    if Reflection.isInteger(type) or Reflection.isFloat(type)
    {
        return String.from(strings().lens_TypeNumber)
    }

    if type == #typeof(Core.String)
    {
        return String.from(strings().lens_TypeText)
    }

    var result: String
    for value, index in Tokenize.split(CommandLine.valueHelp(type).toString(), '|'_u8)
    {
        if index
        {
            result.append(" | ")
        }

        result.append(value)
    }

    return result
}

// Returns the value the tokens `arguments` give the argument `name`, empty when they give none; the values of a list are joined.
private func givenValue(arguments: [..] const String, name: string)->String
{
    var result:   #returntype
    var isInside: bool
    for argument in arguments
    {
        let token = argument.toString()
        let typed = optionName(token)
        if typed.count
        {
            isInside = CommandLine.isSameName(name, typed)
        }

        if not isInside
        {
            continue
        }

        if not result.isEmpty()
        {
            result.append(' '_u8)
        }

        result.append(typed.count ? Commands.valueOf(token) orelse "" : token)
    }

    return result
}

// A command line typed in the console, read against the options its command declares.
private struct TypedLine
{
    line:       String             // The line as the stable name and the names of the arguments spell it.
    tokens:     Array!{String}     // The arguments of the line, each `name: value`, when `isResolved`.
    isResolved: bool               // Whether the words were read against the arguments of the command.
    problem:    String             // The shortened name that fits several arguments, or empty.
    partial:    String             // The start of a name that ends the line, or empty.
    hint:       String             // The arguments the line can still be given.
}

private impl TypedLine
{
    // Reads the words `rest` typed after the command `name`. Without a `type`, or while a quote is
    // open, they are kept as typed.
    func read(name, rest: string, type: maybe typeinfo)->TypedLine
    {
        var result: #returntype
        result.line = name
        if rest.count
        {
            result.line.append(' '_u8)
            result.line.append(rest)
        }

        if not type
        {
            return result
        }

        let tokens     = catch CommandLine.tokenize(rest) { return result }
        let resolution = ArgumentResolution.resolve(tokens.toSlice(), type)
        result.line       = commandLineText(name, resolution.tokens.toSlice())
        result.tokens     = resolution.tokens
        result.isResolved = true
        result.partial    = resolution.partial
        result.problem    = resolution.problem
        result.hint       = resolution.hint
        return result
    }

    // Makes `row`, which holds the tokens of the line, unusable when an option of the line is
    // ambiguous, unknown or given a value it cannot take, and says so.
    mtd check(row: *Entry, type: maybe typeinfo, ended: bool)
    {
        if .isResolved
        {
            row.arguments = .tokens
        }

        if not .problem.isEmpty()
        {
            row.disabled = true
            row.detail   = Format.toString(strings().lens_AmbiguousOption, .problem.toString())
            return
        }

        if not type or row.disabled
        {
            return
        }

        let options = CommandLine.options(type)
        if let unknown = unknownArgument(row.arguments.toSlice(), options.toSlice())
        {
            // The start of a name is not wrong, only unfinished: the arguments under it complete it.
            if not .partial.isEmpty() and
               not ended and
               findOption(options.toSlice(), .partial, prefix: true) != NoOption
            {
                row.disabled = true
                row.detail.clear()
                return
            }

            row.disabled = true
            row.detail   = Format.toString(strings().lens_UnknownOption, unknown)
        }
        else if let invalid = invalidValue(row.arguments.toSlice(), options.toSlice())
        {
            row.disabled = true
            row.detail   = Format.toString(strings().lens_InvalidValue, invalid)
        }
        else if waitingOption(row.arguments.toSlice(), options.toSlice())
        {
            // The line is not wrong, only unfinished: the arguments under it say what is missing.
            row.disabled = true
            row.detail.clear()
        }
    }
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
        let name = resolved.name
        for route in routes where route.info.name == name
        {
            .addWindowInvocation(route, resolved.rest, ended)
            return true
        }

        for entry in entries where entry.spec.name == name
        {
            let type = entry.spec.argumentType
            let read = TypedLine.read(name, resolved.rest, type)
            let row  = .addInvocation(read.line, entry.spec.title, helpText(entry.spec.title, entry.spec.description, entry.spec.argumentHelp, type), entry.spec.argumentRequired, entry.disabled, entry.reason)
            row.bindId        = entry.spec.name
            row.catalogTarget = entry.target
            row.signature     = read.hint
            read.check(row, type, ended)
            if type
            {
                .addArgumentRows(row, type, read.partial, ended)
            }

            return true
        }

        return false
    }

    // Adds one row per option of `type`, the struct the command of `row` parses its tokens into, in
    // the order they are declared: what each takes and does, or the value the line gives it.
    //
    // The values an enum or a bool option takes follow it while they are being typed. An option
    // that still waits for its value holds the others back, and an option name being typed leaves
    // only the options it matches.
    mtd addArgumentRows(row: *const Entry, type: typeinfo, partialName: string, ended: bool)
    {
        let arguments = row.arguments.toSlice()
        let options   = CommandLine.options(type)
        let count     = arguments.count
        let last      = count ? arguments[count - 1].toString() : ""

        // The argument whose value is being typed, and how much of the value is typed.
        var valueOf         = waitingOption(arguments, options.toSlice())
        var partial: string = ""
        if not valueOf and not ended
        {
            let option = findOption(options.toSlice(), last)
            let value  = Commands.valueOf(last) orelse ""
            if option and
               (Reflection.isEnum(option.type) or Reflection.isBool(option.type)) and
               not isValueOf(option.type, value)
            {
                valueOf = option
                partial = value
            }
        }

        let waits     = valueOf != null
        let typedName = not ended and not valueOf ? partialName : ""
        var section: maybe *Section
        for ref option in options
        {
            if typedName.count and (not match(typedName, option.name).matched or not givenValue(arguments[until count - 1], option.name).isEmpty())
            {
                continue
            }

            if not section
            {
                section            = .results.addSection("")
                section.invocation = true
                section.table      = true
            }

            var spelled: String = option.name
            spelled.append(':'_u8)
            let current    = valueOf == option
            let value      = current ? String{} : givenValue(typedName.count ? arguments[until count - 1] : arguments, option.name)
            with let entry = section.addEntry(spelled)
            {
                .bindId        = row.bindId
                .catalogTarget = row.catalogTarget
                .target        = row.target
                .monoTitle     = true
                .monoDetail    = true
                .about         = Properties.resolveText(option.help)
                .answered      = true
                .arguments     = row.arguments
                if not value.isEmpty()
                {
                    .argument = .Given
                    .detail   = value
                    .disabled = true
                }
                else
                {
                    .argument        = .Offered
                    .detail          = argumentTypeText(option.type)
                    .disabled        = waits or current
                    .completesOption = true
                    if typedName.count
                    {
                        .arguments.removeBack()
                    }

                    .arguments.add(#move spelled)
                }
            }

            if current and (Reflection.isEnum(option.type) or Reflection.isBool(option.type))
            {
                .addValueRows(section, row, option, partial)
            }
        }
    }

    // Adds to `section` the values of the enum or bool `option` that `partial` starts, each ending the
    // line of `row`, whose last argument waits for one.
    mtd addValueRows(section: *Section, row: *const Entry, option: *const CommandLine.Option, partial: string)
    {
        let values = CommandLine.valueHelp(option.type)
        for value in Tokenize.split(values.toString(), '|'_u8) where Utf8.startsWith(value, partial, .Latin1NoCase)
        {
            with let entry = section.addEntry(value)
            {
                .bindId        = row.bindId
                .catalogTarget = row.catalogTarget
                .target        = row.target
                .monoTitle     = true
                .answered      = true
                .argument      = .Value
                .arguments     = row.arguments
                .arguments.removeBack()
                .arguments.add(Format.toString("%: %", option.name, value))
            }
        }
    }

    // Adds the section of the command line `line`, titled `title` with `help` under it, and returns
    // its row, which holds the argument tokens.
    //
    // The row cannot be chosen, and says why, when a quote is left open, when the owner of the
    // command declines it for `reason`, or when it needs arguments and has none.
    mtd addInvocation(line, title, help: string, argumentRequired, declined: bool, reason: string)->*Entry
        where ends .results.sections
    {
        let section = .results.addSection("")
        section.note       = help
        section.invocation = true
        section.page       = true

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

        // A command may be unavailable without saying why.
        if declined or why.count > 0
        {
            result.disabled = true
            result.detail   = why
            result.declined = declined and failure.value() == null
        }

        return result
    }

    // Adds the command line that `route` runs on a window with the words `rest`, then its arguments
    // and the examples of its command.
    mtd addWindowInvocation(route: *const CommandRoute, rest: string, ended: bool)
    {
        let info   = ref route.info
        let target = unwrap route.target
        let state  = target.sendComputeCommandStateEvent(info.name)
        let type   = route.argumentType
        let typed  = TypedLine.read(info.name, rest, type)
        let row    = .addInvocation(typed.line, info.title, helpText(info.title, info.description, info.argumentHelp, type), info.argumentRequired, not info.enabled, info.reason)
        with row
        {
            .bindId    = info.name
            .target    = target
            .signature = typed.hint
            .checkable = state.updatedFields.has(.Checked)
            .checked   = state.updatedFields.has(.Checked) and state.checked
            .critical  = state.updatedFields.has(.RenderingHint) and state.renderingHint.has(.Critical)
            if state.updatedFields.has(.Icon)
            {
                .glyph = state.icon
            }

            if state.updatedFields.has(.Shortcut)
            {
                .shortcut = state.shortcut
            }
        }

        typed.check(row, type, ended)
        if type
        {
            .addArgumentRows(row, type, typed.partial, ended)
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
        where ends .results.sections
    {
        if .catalogSources.isEmpty()
        {
            return
        }

        let catalog         = catch .moduleCatalog()
        {
            return
        }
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
                let type = window ? window.argumentType : module!.spec.argumentType
                let rest = tokens[1 to]
                if type
                {
                    .arguments = ArgumentResolution.resolve(rest, type).tokens
                }
                else
                {
                    .arguments.add(rest)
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
        where ends any Wnd.children
    {
        if not .resultToast
        {
            .resultToast = Toast.create(unwrap .parent)
        }

        .resultToast.show(line, detail, tone)
    }

    // Keeps `line` first among the command lines run last.
    mtd rememberLine(line: string)
        where ends .history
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
        if .foundCommand
        {
            // The page answers a search: its command is written whole before its arguments.
            .setQuery(.completionOf(.results.sections[0]!.entries[0]))
            return true
        }

        if not .showsCommandLine()
        {
            return .completeSearch()
        }

        if .chosenIsCompletable()
        {
            .setQuery(.chosenCompletion())
            return true
        }

        for section in .results.sections where section!.table
        {
            for ref entry in section.entries where not entry.disabled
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
        for section in .results.sections where section!.page
        {
            return true
        }

        return false
    }

    // Writes `text` into the input and remembers it, to tell a repeated `Tab` from an edit.
    mtd writeCompletion(text: String)
        where ends any EditBox.children
    {
        .tabWritten = text
        .setQuery(text)
    }
}
