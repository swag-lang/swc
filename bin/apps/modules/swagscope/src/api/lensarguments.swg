#global internal
#global namespace Viewer

using Core, Gui

struct PositionOptions
{
    #[CommandLine.ArgParams(help: "Position to go to, written as this viewer shows it.")]
    position: String
}

// Parses a position without interpreting its document-specific notation.
func positionArgument(arguments: [..] const string)->String
{
    var options: PositionOptions
    discard catch CommandLine.parse(ref options, arguments) { return {}; }
    return #move options.position
}

impl LensEntries
{
    #[Swag.Discardable]
    mtd addOptionInvocation(id: WndId, option, value, title: string, icon: ThemeIcons, disabled = false, checked = false)->maybe *Lens.Entry
    {
        let token = Format.toString("--%=%", option, value)
        return .addInvocation(id, [token.toString()], title, icon, disabled: disabled, checked: checked)
    }
}

// Uses the reflected enum spelling accepted by CommandLine.parse for an option value.
func enumOption!{T}(option: string, value: T)->String
{
    return Format.toString("--%=%", option, Reflection.enumName(#typeof(T), ref value, fullyQualified: false))
}

// Resolves the viewer's own command when it receives a GUI event from a local control.
func executeCommand(source: LensSource, theme: *Theme, event: *CommandEvent)->bool
{
    var commands  = LensEntries.resolve(event.id, theme)
    let arguments = CommandLine.argumentViews(event.arguments.toSlice())
    source(ref commands)
    return commands.runCommand(event.id, arguments.toSlice())
}
