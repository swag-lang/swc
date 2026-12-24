#global public
#global namespace Viewer

using Core, Gui

// Collects the active viewer's GUI commands and contextual lens entries.
//
// The host calls the viewer's [[Viewer.LensSource]] to resolve a command by name or present rows
// under the viewer's name. Give a command a stable identifier so invocation can resolve it without
// opening the lens. For presentation, a row is shown when the query matches its title or viewer.
struct LensEntries
{
    public
    {
        label: String     // Section the rows stand under: the name of the viewer.

        readonly
        {
            prefix: Lens.Prefix           // Search category, or Actions when resolving a named command.
            collectingShortcuts: bool     // Whether to include actions normally shown after a query.
            collectingCommands:  bool     // Whether the caller can supply arguments to named commands.
        }

        // What the reader typed, without its prefix: the query of `results`.
        readonly query: String
    }

    results:          maybe *Lens.Results
    commandTarget:    maybe *Wnd
    requestedId:      WndId = ""
    resolvedIcon:     ThemeIcons
    resolved:         Lens.Entry
    invoke:           maybe func||([..] const string)
    positionInvoke:   maybe func||(string)
    argumentHelp:     String
    argumentType:     maybe typeinfo     // Struct the named command parses its tokens into, whose options the console explains.
    argumentRequired: bool
    theme:            *Theme
    section:          maybe *Lens.Section
    labelAnswers:     bool     // Whether the query names the viewer, which brings every row.
}

impl LensEntries
{
    // Starts the rows of the viewer named `label` for `results`, borrowing `theme` for their glyphs.
    // The theme must outlive these entries.
    //
    // A viewer adds dozens of rows for each keystroke, and the label is the same for all of them,
    // so it is matched once here; every row is matched against the query `results` folded once.
    func create(results: *Lens.Results, label: string, theme: *Theme)->LensEntries
        where result from results or theme
    {
        return LensEntries{results: results,
                           label: label,
                           query: results.query,
                           prefix: results.prefix,
                           collectingShortcuts: results.collectingShortcuts,
                           collectingCommands: results.collectingCommands,
                           theme: theme,
                           labelAnswers: Lens.match(results.folded, label).matched}
    }

    // Evaluates a named action without a lens or a search query.
    internal func resolve(id: WndId, theme: *Theme)->LensEntries
        where result from id or theme
    {
        return LensEntries{requestedId: id, theme: theme, prefix: .Action, collectingShortcuts: true, collectingCommands: true}
    }

    internal mtd commandState(id: WndId)->CommandStateEvent
    {
        if let target = .resolved.target
        {
            return target.sendComputeCommandStateEvent(id)
        }

        var state = CommandStateEvent{id: id}
        if not .resolved.run and not .invoke and not .positionInvoke
        {
            return state
        }

        state.updatedFields    |= .Name | .Icon | .Disabled
        state.name             = .resolved.title
        state.icon             = .theme.icon(.resolvedIcon, .theme.metrics.menuPopup_IconSize)
        state.disabled         = .resolved.disabled
        state.help             = .resolved.about
        state.argumentHelp     = .argumentHelp
        state.argumentType     = .argumentType
        state.argumentRequired = .argumentRequired
        if .resolved.checked or .resolved.checkable
        {
            state.updatedFields.add(.Checked)
            state.checked = .resolved.checked
        }

        if not .resolved.shortcut.isEmpty()
        {
            state.updatedFields.add(.Shortcut)
            state.shortcut = .resolved.shortcut
        }

        if .resolved.disabled and not .resolved.monoDetail and not .resolved.detail.isEmpty()
        {
            state.updatedFields.add(.Reason)
            state.reason = .resolved.detail
        }

        state.accepted = true
        return state
    }

    internal mtd runCommand(id: WndId, arguments: [..] const string)->bool
    {
        if let target = .resolved.target
        {
            target.sendCommandEvent(id, arguments)
            return true
        }

        if not .resolved.run and not .invoke and not .positionInvoke
        {
            return false
        }

        if not .resolved.disabled
        {
            if .invoke
            {
                .invoke(arguments)
            }
            else if .positionInvoke
            {
                if not arguments.count
                {
                    .positionInvoke("")
                }
                else
                {
                    let position = positionArgument(arguments)
                    if not position.isEmpty()
                    {
                        .positionInvoke(position)
                    }
                }
            }
            else if not arguments.count
            {
                .resolved.run!()
            }
        }

        return true
    }

    // Adds a row titled `title` with the shared action `icon` and the command implementation `run`.
    //
    // `shortcut` names the key that runs the same command, written at the end of the row; a
    // `checked` row is the choice or the setting in force, and a `disabled` one shows faint and
    // cannot be chosen. Returns `null` when the query answers neither the row nor the viewer.
    // A stable `bindId` identifies the GUI command and `defaultKey` records its chord.
    // Set `answered` when the viewer has already resolved the query, as for a typed position.
    // `help` describes what a named command does. Without `listed`, the command keeps its name and
    // its key but shows nowhere, because a command of the window already offers it: only its whole
    // name typed in the console finds it.
    #[Swag.Discardable]
    mtd add(title: string, icon: ThemeIcons, run: func||(), checked = false, disabled = false, shortcut: string = "", defaultKey: KeyShortcut = {}, bindId: WndId = "", answered = false, help: string = "", listed = true)->maybe *Lens.Entry
    {
        if not listed and
           not (.prefix == .Action and .query == bindId) and
           not .requestedId.count and
           not .collectingShortcuts and
           not .collectingCommands
        {
            return null
        }

        var entry: maybe *Lens.Entry
        if .requestedId.count
        {
            if bindId != .requestedId or .resolved.run or .resolved.target
            {
                return null
            }

            .resolvedIcon = icon
            entry         = ref .resolved
            entry.title   = title
        }
        else
        {
            entry = .matchEntry(title, answered, bindId)
        }

        if not entry
        {
            return null
        }

        with entry
        {
            .glyph = me.theme.icon(icon, me.theme.metrics.menuPopup_IconSize)
            if bindId.count and me.commandTarget
            {
                .target = me.commandTarget
            }
            else
            {
                .run = run
            }

            .checked              = checked
            .disabled             = disabled
            .about                = help
            .bindId               = bindId
            .defaultKey.key       = defaultKey.key
            .defaultKey.modifiers = defaultKey.modifiers
            if defaultKey.key == .OemPlus
            {
                .alternateDefaultKey = {modifiers: defaultKey.modifiers, key: .Add}
            }
            else if defaultKey.key == .OemMinus
            {
                .alternateDefaultKey = {modifiers: defaultKey.modifiers, key: .Subtract}
            }

            .shortcut = defaultKey.key == .None ? String.from(shortcut) : Input.formatKeyShortcut(defaultKey.modifiers, defaultKey.key)
        }

        return entry
    }

    // Registers a command that accepts a value from a caller or a contextual result.
    // The handler interprets an empty argument as an invocation from the command catalog.
    internal mtd addArgumentCommand(id: WndId, title: string, icon: ThemeIcons, run: func||([..] const string), disabled = false, defaultKey: KeyShortcut = {}, list = true, argumentHelp: string = "", argumentType: maybe typeinfo = null)
        where .argumentType keeps argumentType
        where .invoke keeps run
    {
        if .describeArgumentCommand(id, title, icon, disabled, defaultKey, list)
        {
            .invoke           = run
            .argumentHelp     = argumentHelp
            .argumentType     = argumentType
            .argumentRequired = not list
        }
    }

    internal mtd addPositionCommand(id: WndId, title: string, icon: ThemeIcons, run: func||(string), disabled = false, defaultKey: KeyShortcut = {}, list = true)
        where .positionInvoke keeps run
    {
        if .describeArgumentCommand(id, title, icon, disabled, defaultKey, list)
        {
            .positionInvoke = run
            .argumentHelp   = "Use position: with the position format of the current viewer."
            .argumentType   = PositionOptions
        }
    }

    private mtd describeArgumentCommand(id: WndId, title: string, icon: ThemeIcons, disabled: bool, defaultKey: KeyShortcut, list: bool)->bool
    {
        if .requestedId.count
        {
            if .requestedId != id or .resolved.run or .resolved.target or .invoke or .positionInvoke
            {
                return false
            }

            .resolved.title    = title
            .resolved.disabled = disabled
            .resolved.shortcut = defaultKey.key != .None ? Input.formatKeyShortcut(defaultKey.modifiers, defaultKey.key) : String{}
            .resolvedIcon      = icon
            return true
        }

        if (list or .collectingCommands) and .prefix != .Line
        {
            if let entry = .matchEntry(title, answered: false, id: id)
            {
                entry.target               = .commandTarget
                entry.bindId               = id
                entry.glyph                = .theme.icon(icon, .theme.metrics.menuPopup_IconSize)
                entry.disabled             = disabled
                entry.defaultKey.key       = defaultKey.key
                entry.defaultKey.modifiers = defaultKey.modifiers
                if defaultKey.key != .None
                {
                    entry.shortcut = Input.formatKeyShortcut(defaultKey.modifiers, defaultKey.key)
                }
            }
        }

        return false
    }

    // Presents one value of a command registered by the viewer, with an owned argument.
    #[Swag.Discardable]
    internal mtd addInvocation(id: WndId, arguments: [..] const string, title: string, icon: ThemeIcons, checked = false, disabled = false, answered = false)->maybe *Lens.Entry
    {
        if .requestedId.count
        {
            return null
        }

        if let entry = .matchEntry(title, answered, id)
        {
            entry.id     = id
            entry.target = .commandTarget
            for argument in arguments
            {
                entry.arguments.add(argument)
            }

            entry.glyph    = .theme.icon(icon, .theme.metrics.menuPopup_IconSize)
            entry.checked  = checked
            entry.disabled = disabled
            return entry
        }

        return null
    }

    // Presents a viewer command with the same state and routing as a command on a menu or button.
    internal mtd addCommand(id: WndId, target: *Wnd)
        where .resolved.target keeps target
        where me keeps id
        where me keeps target
        where ends any Lens.Results.sections
        where ends any Lens.Section.entries
    {
        if .requestedId.count
        {
            if id == .requestedId and not .resolved.run and not .resolved.target
            {
                .resolved.target = target
            }

            return
        }

        let state = target.sendComputeCommandStateEvent(id)
        if state.hidden
        {
            return
        }

        let title = state.updatedFields.has(.LongName) ? state.longName : state.name
        if title.isEmpty()
        {
            return
        }

        if let entry = .matchEntry(title, answered: false, id: id)
        {
            entry.glyph  = state.icon
            entry.target = target
            if not .commandTarget
            {
                entry.run = func|target, id|() { target.sendCommandEvent(id) }
            }

            entry.checked    = state.checked
            entry.checkable  = state.updatedFields.has(.Checked)
            entry.disabled   = state.disabled
            entry.critical   = state.renderingHint.has(.Critical)
            entry.bindId     = id
            entry.shortcut   = state.shortcut
            entry.detail     = state.disabled ? state.reason : String{}
            for shortcut in target.keyShortcuts where shortcut.id == id
            {
                entry.defaultKey = shortcut
                break
            }
        }
    }

    private mtd matchEntry(title: string, answered: bool, id: string = "")->maybe *Lens.Entry
    {
        // The row takes the answer of its title along, so the lens does not match it again.
        let results = unwrap .results
        var found   = Lens.match(results.folded, title)

        // The console finds a command by its stable name as well.
        if not found.matched and .prefix == .Action and id.count
        {
            found = Lens.match(results.folded, id)
            found.spans.clear()
        }

        if not answered and not .labelAnswers and not found.matched
        {
            return null
        }

        if not .section
        {
            .section = results.addSection(.label)
        }

        return .section.addEntry(title, #move found)
    }

    // Adds one of the zoom commands every reading viewer shares, at the zoom `percent` in force,
    // running `run` with the level it asks for already captured.
    //
    // A reading viewer adds all three: one notch in, one notch out, and back to the actual size;
    // see [[Viewer.zoomTarget]] for the level each one asks for.
    #[Swag.Discardable]
    mtd addZoom(command: ZoomCommand, percent: u32, run: func||())->maybe *Lens.Entry
    {
        let texts = appStrings()
        switch #complete command
        {
        case .In:    return .add(texts.cmd_ZoomIn, .ZoomIn, run, disabled: percent >= MaxZoom, defaultKey: {modifiers: .Control, key: .OemPlus}, bindId: "scope.viewer.zoomIn")
        case .Out:   return .add(texts.cmd_ZoomOut, .ZoomOut, run, disabled: percent <= MinZoom, defaultKey: {modifiers: .Control, key: .OemMinus}, bindId: "scope.viewer.zoomOut")
        case .Reset: return .add(texts.cmd_ZoomReset, .ActualSize, run, checked: percent == 100, defaultKey: {modifiers: .Control, key: .D0}, bindId: "scope.viewer.zoomReset")
        }
    }
}

// Returns the words of a lens row made from `title`, a format with one `%`, and `value`, the place
// it goes to, followed by `typed` when it spells that place otherwise, so the row answers the
// query it came from.
func jumpRowText(title: string, value: string, typed: string)->String
{
    let query = Latin1.trim(typed)
    if Utf8.compare(query, value, .Latin1NoCase) == 0
    {
        return Format.toString(title, value)
    }

    return Format.toString(title, Format.toString("% (%)", value, query))
}

// Tab stops a reader can choose in text and code, in space advances.
const TabWidths: [3] s32 = [2, 4, 8]

// Returns the words of the lens row choosing the tab stop `width`, after `title`.
func tabWidthRowText(title: string, width: s32)->String => Format.toString("% · %", title, width)

// The zoom commands every reading viewer offers in the lens.
enum ZoomCommand
{
    In        // One notch larger.
    Out       // One notch smaller.
    Reset     // The actual size.
}

// Returns the zoom `command` asks for from `percent`.
func zoomTarget(command: ZoomCommand, percent: u32)->u32
{
    switch #complete command
    {
    case .In:    return zoomIn(percent)
    case .Out:   return zoomOut(percent)
    case .Reset: return 100
    }
}

// Answers the lens with the rows of one viewer.
//
// The host calls it for every query while the viewer is the one on screen. Each row runs after
// the lens has closed, with the viewer's floating commands on screen, so a menu or a sheet a row
// opens from one of the viewer's buttons opens where it always does.
alias LensSource = func||(*LensEntries)
