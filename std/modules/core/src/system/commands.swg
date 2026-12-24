#global public
#global namespace Commands

using Core.Errors

private func commandError(format: string, value: string)->BadParameterError
{
    return {Errors.mkString(Format.toString(format, value))}
}

// Describes a named operation and its arguments for a presenter.
//
// Every command says what it is for and what its arguments take, whoever presents it: a lens, a
// console, MCP or a script. [[Core.Commands.Catalog.add]] refuses a spec whose `description` is
// empty or only repeats its `title`, and one that takes arguments without saying what they are.
struct Spec
{
    public
    {
        name:             string = ""        // Stable identifier accepted by [[Core.Commands.Catalog.run]].
        title:            string = ""        // Short, readable title.
        description:      string = ""        // What the command is for and what it changes, in words other than its title. Required.
        argumentHelp:     string = ""        // Meaning and format of the argument tokens. Required when the command takes arguments.
        argumentRequired: bool               // Whether at least one argument token is required.
        argumentType:     maybe typeinfo     // Struct the tokens are parsed into with [[Core.Commands.parse]], whose fields a presenter can complete.
    }
}

impl Spec
{
    // Reports whether the command says what it is for, in words other than its title.
    mtd const hasPurpose()->bool => .description.count != 0 and .description != .title

    // Reports whether the command that takes arguments says what they are. A command that takes none
    // has nothing to say.
    mtd const hasArgumentHelp()->bool => (not .argumentRequired and .argumentType == null) or .argumentHelp.count != 0

    // Fails when the command lacks a name, a purpose, or the help of the arguments it takes.
    mtd const validate() fail
    {
        if not .name.count
        {
            fail BadParameterError{"A command needs a name"}
        }

        if not .hasPurpose()
        {
            fail commandError("Command [[%]] needs a description of what it is for, in words other than its title", .name)
        }

        if not .hasArgumentHelp()
        {
            fail commandError("Command [[%]] takes arguments and needs the help of what they are", .name)
        }
    }
}

// Receives a typed result synchronously. Copy any data needed after the call returns.
alias Receive = func||(value: any) fail

// Runs an operation with borrowed argument tokens and an optional result receiver.
alias Invoke = func||(name: string, arguments: [..] const string, receive: maybe Receive) fail

// Pairs command help with an operation bound to a specific instance.
//
// The operation validates its tokens and may send a typed result to the receiver.
// A catalog copies the description strings. Keep the closure's borrowed state alive while
// the binding is registered.
struct Binding
{
    public
    {
        spec:        Spec            // Display and invocation metadata.
        disabled:    bool            // Whether the target currently declines the command.
        reason:      string = ""     // Explanation when disabled.
        late invoke: Invoke          // Operation bound to the target.
    }
}

impl Binding
{
    // Runs the bound operation on the calling thread.
    //
    // Fails when the command is disabled, required arguments are missing, or the operation or
    // receiver reports an error.
    mtd const run(arguments: [..] const string = [], receive: maybe Receive = null) fail
    {
        if .disabled
        {
            fail .reason.count ? commandError("%", .reason) : commandError("Command [[%]] is disabled", .spec.name)
        }

        if .spec.argumentRequired and not arguments.count
        {
            fail commandError("Command [[%]] needs arguments", .spec.name)
        }

        try .invoke(.spec.name, arguments, receive)
    }
}

// Owns a snapshot of a command's description.
struct Description
{
    public
    {
        name:             String             // Stable identifier.
        title:            String             // Short, readable title.
        description:      String             // Purpose and observable side effects.
        argumentHelp:     String             // Meaning and format of the argument tokens.
        argumentRequired: bool               // Whether at least one argument token is required.
        argumentType:     maybe typeinfo     // Struct the tokens are parsed into, whose fields a presenter can complete.
    }
}

// Describes an operation exposed by a particular target.
struct Entry
{
    public
    {
        target:   String          // Instance identifier for command dispatch.
        label:    String          // Human-readable label of the instance.
        spec:     Description     // Owned command metadata.
        disabled: bool            // Whether the target currently declines the command.
        reason:   String          // Explanation when disabled.
    }
}

private struct RegisteredBinding
{
    spec:        Description
    disabled:    bool
    reason:      String
    late invoke: Invoke
}

private struct Registration
{
    id:       String
    label:    String
    bindings: Array!{RegisteredBinding}
}

// Finds and runs named operations on explicitly registered targets.
//
// The owner chooses which instances to register and when to invoke their operations. Use one
// thread to access the catalog and run the operations. Callbacks run synchronously on that
// thread and must not mutate this catalog during dispatch.
#[Swag.Opaque]
struct Catalog
{
    registrations: Array!{Registration}
}

impl Catalog
{
    // Returns the position of a registered target, or [[Swag.U64.Max]] when there is none.
    private mtd const findTarget(target: string)->u64
    {
        for ref current, index in .registrations where current.id == target
        {
            return index
        }

        return Swag.U64.Max
    }

    // Fails when a new command is incomplete or repeats the name of another one of the target.
    private func checkBindings(bindings: [..] const Binding, existing: [..] const RegisteredBinding) fail
    {
        for ref binding, index in bindings
        {
            try binding.spec.validate()
            let name  = binding.spec.name
            var taken = false
            for ref other in bindings[until index] where other.spec.name == name
            {
                taken = true
            }

            for ref other in existing where other.spec.name == name
            {
                taken = true
            }

            if taken
            {
                fail commandError("Command [[%]] is already bound to this target", name)
            }
        }
    }

    // Registers a target and its operations. Copies the identifier, label, and bindings.
    //
    // Fails before registration if the identifier is empty or already registered, if the
    // target has no operations, or if any of its commands lacks a name, a purpose or the help of
    // its arguments, as [[Core.Commands.Spec.validate]] checks, or repeats a name.
    mtd add(target, label: string, bindings: [..] const Binding) fail
        where ends .registrations
    {
        if not target.count or not bindings.count
        {
            fail BadParameterError{"A command target needs an identifier and at least one command"}
        }

        if .findTarget(target) != Swag.U64.Max
        {
            fail commandError("Command target [[%]] is already registered", target)
        }

        try checkBindings(bindings, [])
        var registration = Registration{id: target, label: label}
        registration.bindings.reserve(bindings.count)
        for ref binding in bindings
        {
            registration.bindings.add(registered(binding))
        }

        .registrations.add(#move registration)
    }

    // Removes `target` and its bindings, returning whether it was registered.
    mtd remove(target: string)->bool
        where ends .registrations
    {
        let index = .findTarget(target)
        if index == Swag.U64.Max
        {
            return false
        }

        .registrations.removeAtOrdered(index)
        return true
    }

    // Lists commands in registration order. An empty `target` lists all registered targets.
    //
    // The returned entries own their identifiers and descriptions.
    mtd const entries(target: string = "")->Array!{Entry}
    {
        var result: #returntype
        for ref current in .registrations where not target.count or current.id == target
        {
            for ref binding in current.bindings
            {
                result.add({target: current.id, label: current.label, spec: binding.spec,
                            disabled: binding.disabled, reason: binding.reason})
            }
        }

        return result
    }

    // Executes `name` on `target` and optionally passes its result to `receive`.
    //
    // Fails for an unknown target or command, a disabled command, missing required arguments,
    // or an error reported by the operation or result receiver. An error from the receiver can occur after an
    // operation has changed the target.
    mtd const run(target, name: string, arguments: [..] const string = [], receive: maybe Receive = null) fail
    {
        let index = .findTarget(target)
        if index == Swag.U64.Max
        {
            fail commandError("Unknown command target [[%]]", target)
        }

        for ref binding in .registrations[index].bindings where binding.spec.name == name
        {
            let call = Binding{spec: {name: name, argumentRequired: binding.spec.argumentRequired},
                               disabled: binding.disabled, reason: binding.reason, invoke: binding.invoke}
            try call.run(arguments, receive)
            return
        }

        fail BadParameterError{Errors.mkString(Format.toString("Target [[%]] has no command [[%]]", target, name))}
    }
}

// Adopts a settings record that a command of [[Core.Commands.addSettings]] changed.
interface IAdoptSettings
{
    // Validates and adopts `changed`, a changed copy of the registered record.
    //
    // Makes it the record in force and shows its effect, or fails to leave the record in force
    // as it is.
    mtd adoptSettings(changed: any) fail
}

// Registers the commands that read and change the settings record `record` on `target`.
//
// `<prefix>.get` answers with the record. `<prefix>.set` parses its tokens into a copy of the
// record with [[Core.Commands.parse]], one `name: value` per setting, a nested setting
// named through its struct (`render.fog: true`), and hands the copy to `owner`, which adopts
// it. Every field is a setting, found by reflection, unless [[Core.CommandLine.ArgParams]]
// hides it; the help of `<prefix>.set` lists them with the values they take.
//
// `target` is added with `label` unless it is registered already, in which case the two
// commands join its own. `record` and `owner` are borrowed while the catalog holds them.
// Fails when a name is empty or already bound to the target.
func addSettings!{T}(catalog: *Catalog, target, label, prefix: string, record: *T, owner: IAdoptSettings, readTitle, changeTitle: string) fail
{
    var readName = String.from(prefix)
    readName.append(".get")
    var changeName = String.from(prefix)
    changeName.append(".set")

    var help = String.from("Give each setting to change as name: value:\n")
    help.append(argumentHelp(#typeof(T)))

    let read: Invoke = func|record|(_, arguments, receive) fail
    {
        if arguments.count
        {
            fail BadParameterError{"Reading settings takes no arguments"}
        }

        if receive
        {
            try receive(deref record)
        }
    }

    let change: Invoke = func|record, owner|(_, arguments, _) fail
    {
        var changed = deref record
        discard try parse(ref changed, arguments)
        try owner.adoptSettings(changed)
    }

    let bindings: [2] Binding = [{spec: {name: readName, title: readTitle, description: "Answers with every setting and its value."}, invoke: read}, {spec: {name: changeName, title: changeTitle, description: "Changes the named settings and keeps the others.",
                                                                                                                                                             argumentHelp: help, argumentRequired: true, argumentType: #typeof(T)}, invoke: change}]

    try catalog.join(target, label, bindings)
}

impl Catalog
{
    // Registers `bindings` on `target`, after the operations it already has, or adds the target
    // with `label` when it is not registered yet. Copies the label and bindings.
    //
    // Fails before registration if a command lacks a name, a purpose or the help of its
    // arguments, as [[Core.Commands.Spec.validate]] checks, or repeats a name already bound to the
    // target.
    mtd join(target, label: string, bindings: [..] const Binding) fail
        where ends .registrations
    {
        let index = .findTarget(target)
        if index == Swag.U64.Max
        {
            try .add(target, label, bindings)
            return
        }

        let current = ref .registrations[index]
        try checkBindings(bindings, current.bindings.toSlice())
        for ref binding in bindings
        {
            current.bindings.add(registered(binding))
        }
    }
}

// Copies `binding` into the catalog, its description owned.
private func registered(binding: *const Binding)->RegisteredBinding
{
    let spec = ref binding.spec
    return {spec: {name: spec.name, title: spec.title, description: spec.description,
                   argumentHelp: spec.argumentHelp, argumentRequired: spec.argumentRequired,
                   argumentType: spec.argumentType},
            disabled: binding.disabled, reason: binding.reason, invoke: binding.invoke}
}
