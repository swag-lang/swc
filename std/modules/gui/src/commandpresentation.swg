#global public

// Copies the shared description of a named operation into a GUI command's presentation state.
func describeCommand(event: *CommandStateEvent, spec: Core.Commands.Spec)
    where event.argumentType keeps spec
{
    event.name             = spec.title
    event.help             = spec.description
    event.argumentHelp     = spec.argumentHelp
    event.argumentRequired = spec.argumentRequired
    event.argumentType     = spec.argumentType
    event.updatedFields    |= .Name
}
