#global public

using Core

impl ParticleSystem
{
    // Registers particle count and clear operations on one live system.
    //
    // Keep the system at this address until the target is removed from the catalog.
    // Invoke the commands between simulation steps. See [[Core.Commands.Catalog.add]]
    // for registration errors.
    mtd registerCommands(catalog: *Commands.Catalog, target, label: string) fail
        where ends catalog
    {
        let bindings: [2] Commands.Binding = [
            {spec: {name: "prism.particles.count", title: "Count particles",
                    description: "Reports the number of live sprites and volumes in the simulation"},
             invoke: func|system = me|(name, arguments, receive) fail
             {
                 try noParticleArguments(name, arguments)
                 if receive
                 {
                     try receive(system.sprites().count + system.volumes().count)
                 }
             }},
            {spec: {name: "prism.particles.clear", title: "Clear particles",
                    description: "Removes every live sprite and volume from this simulation"},
             invoke: func|system = me|(name, arguments, _) fail
             {
                 try noParticleArguments(name, arguments)
                 system.clear()
             }}]
        try catalog.add(target, label, bindings)
    }
}

impl GpuParticleSystem
{
    // Registers capacity and clear operations on one live GPU system.
    //
    // Keep the system at this address until its target leaves the catalog. Invoke commands
    // on the submission thread between steps. See [[Core.Commands.Catalog.add]] for errors.
    mtd registerCommands(catalog: *Commands.Catalog, target, label: string) fail
        where ends catalog
    {
        let bindings: [2] Commands.Binding = [
            {spec: {name: "prism.particles.capacity", title: "Read particle capacity",
                    description: "Reports the number of slots in the GPU sprite pool"},
             invoke: func|system = me|(name, arguments, receive) fail
             {
                 try noParticleArguments(name, arguments)
                 if receive
                 {
                     try receive(system.capacity)
                 }
             }},
            {spec: {name: "prism.particles.clear", title: "Clear particles",
                    description: "Discards every sprite in the GPU simulation for subsequent draws"},
             invoke: func|system = me|(name, arguments, _) fail
             {
                 try noParticleArguments(name, arguments)
                 system.clear()
             }}]
        try catalog.add(target, label, bindings)
    }
}

private func noParticleArguments(name: string, arguments: [..] const string) fail
{
    if arguments.count
    {
        fail Errors.BadParameterError{Errors.mkString(Format.toString("Command [[%]] takes no arguments", name))}
    }
}
