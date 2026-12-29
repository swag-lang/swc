#global private
#global #[Swag.StrictSafety]

// Reads share their resting state. Writes are ordered even when two passes use the same state.
#test
{
    var tracker: ComputeResourceTracker
    var commands: CommandList
    let original = TextureHandle{1}
    let updated  = TextureHandle{2}
    let buffer   = BufferHandle{2}

    tracker.transition(ref commands, [ComputeAccess.read(original), ComputeAccess.read(updated), ComputeAccess.read(original)])
    Swag.require(commands.isEmpty())

    tracker.transition(ref commands, [ComputeAccess.read(original), ComputeAccess.read(updated),
                                       ComputeAccess.write(updated), ComputeAccess.write(buffer)])
    commands.dispatch(1)
    let beginning = commands.barriersOf(commands.commands[0])
    Swag.require(beginning.count == 2)
    Swag.require(beginning[0].texture == updated and beginning[0].before == .ShaderRead and beginning[0].after == .ShaderWrite)
    Swag.require(beginning[1].buffer == buffer and beginning[1].before == .AnyRead and beginning[1].after == .ShaderWrite)

    tracker.transition(ref commands, [ComputeAccess.write(updated), ComputeAccess.write(updated)])
    commands.dispatch(1)
    let repeated = commands.barriersOf(commands.commands[2])
    Swag.require(repeated.count == 1)
    Swag.require(repeated[0].texture == updated and repeated[0].before == .ShaderWrite and repeated[0].after == .ShaderWrite)

    tracker.transition(ref commands, [ComputeAccess.read(updated), ComputeAccess.read(updated)])
    commands.dispatch(1)
    let reading = commands.barriersOf(commands.commands[4])
    Swag.require(reading.count == 1)
    Swag.require(reading[0].texture == updated and reading[0].before == .ShaderWrite and reading[0].after == .ShaderRead)

    tracker.restore(ref commands)
    let ending = commands.barriersOf(commands.commands[6])
    Swag.require(ending.count == 1)
    Swag.require(ending[0].buffer == buffer and ending[0].before == .ShaderWrite and ending[0].after == .AnyRead)

    tracker.restore(ref commands)
    Swag.require(commands.barriersOf(commands.commands[6]).count == 1)
}
