#global public
#global namespace Commands

using Core.Errors

// Describes a named operation and its command-line arguments for a presenter.
struct Spec
{
    public
    {
        name:             string = ""     // Stable identifier accepted by [[Core.Commands.Catalog.run]].
        title:            string = ""     // Short, readable title.
        description:      string = ""     // Purpose and observable side effects.
        argumentHelp:     string = ""     // Meaning and format of the argument tokens.
        argumentRequired: bool            // Whether at least one argument token is required.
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
            fail BadParameterError{Errors.mkString(.reason.count ? .reason : Format.toString("Command [[%]] is disabled", .spec.name).toString())}
        }

        if .spec.argumentRequired and not arguments.count
        {
            fail BadParameterError{Errors.mkString(Format.toString("Command [[%]] needs arguments", .spec.name))}
        }

        try .invoke(.spec.name, arguments, receive)
    }
}

// Owns a snapshot of a command's description.
struct Description
{
    public
    {
        name:             String     // Stable identifier.
        title:            String     // Short, readable title.
        description:      String     // Purpose and observable side effects.
        argumentHelp:     String     // Meaning and format of the argument tokens.
        argumentRequired: bool       // Whether at least one argument token is required.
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
    // Registers a target and its operations. Copies the identifier, label, and bindings.
    //
    // Fails before registration if the identifier is empty or already registered, if the
    // target has no operations, or if any of its command names are empty or repeated.
    mtd add(target, label: string, bindings: [..] const Binding) fail
    {
        if not target.count or not bindings.count
        {
            fail BadParameterError{"A command target needs an identifier and at least one command"}
        }

        for ref current in .registrations where current.id == target
        {
            fail BadParameterError{Errors.mkString(Format.toString("Command target [[%]] is already registered", target))}
        }

        for ref binding, index in bindings
        {
            if not binding.spec.name.count
            {
                fail BadParameterError{"A command needs a name"}
            }

            for ref earlier in bindings[0 until index] where earlier.spec.name == binding.spec.name
            {
                fail BadParameterError{Errors.mkString(Format.toString("Command [[%]] is already bound to this target", binding.spec.name))}
            }
        }

        var registration = Registration{id: target, label: label}
        registration.bindings.reserve(bindings.count)
        for ref binding in bindings
        {
            let spec = ref binding.spec
            registration.bindings.add({spec: {name: spec.name, title: spec.title, description: spec.description,
                                              argumentHelp: spec.argumentHelp, argumentRequired: spec.argumentRequired},
                                       disabled: binding.disabled, reason: binding.reason, invoke: binding.invoke})
        }

        .registrations.add(#move registration)
    }

    // Removes `target` and its bindings, returning whether it was registered.
    mtd remove(target: string)->bool
    {
        for ref current, index in .registrations where current.id == target
        {
            .registrations.removeAtOrdered(index)
            return true
        }

        return false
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
        for ref current in .registrations where current.id == target
        {
            for ref binding in current.bindings where binding.spec.name == name
            {
                let call = Binding{spec: {name: name, argumentRequired: binding.spec.argumentRequired},
                                   disabled: binding.disabled, reason: binding.reason, invoke: binding.invoke}
                try call.run(arguments, receive)
                return
            }

            fail BadParameterError{Errors.mkString(Format.toString("Target [[%]] has no command [[%]]", target, name))}
        }

        fail BadParameterError{Errors.mkString(Format.toString("Unknown command target [[%]]", target))}
    }
}
