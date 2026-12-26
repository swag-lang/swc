using Core

private struct BakeImpostorArguments
{
    source:     String
    output:     String
    mesh:       u32
    resolution: u32 = 128
    azimuths:   u32 = 8
    elevations: u32 = 5
    sunHour:    f32 = 10.25
    environmentIntensity: f32 = 0.65
    atlas:      bool
    relight:    bool
}

private const BakeImpostorCommand = Commands.Spec{
    name: "prism.asset.impostor.bake",
    title: "Bake Mesh Impostor",
    description: "Capture directional billboards from a static mesh and save a streamable world pack.",
    argumentHelp: "Pass source: and output: paths, mesh: index, and optionally resolution:, azimuths:, elevations:, sunHour:, environmentIntensity: atlas: and relight:.",
    argumentType: BakeImpostorArguments,
    argumentRequired: true}

impl Impostor
{
    // Binds prism.asset.impostor.bake to a device. Invoke between frames on the device's thread
    // and remove the target before closing the device. See [[Core.Commands.Catalog.add]].
    public func registerCommands(device: IDevice, catalog: *Commands.Catalog, target, label: string) fail
        where ends catalog
    {
        let bindings: [1] Commands.Binding = [
            {spec: BakeImpostorCommand, invoke: func|device|(_, arguments, receive) fail
                {
                    var input: BakeImpostorArguments
                    discard try Commands.parse(ref input, arguments)
                    if input.source.isEmpty() or input.output.isEmpty()
                    {
                        fail Errors.BadParameterError{"impostor baking needs source and output paths"}
                    }

                    let scene = try Scene.load(input.source.toString())
                    try bake(device, ref scene, input.mesh, input.output.toString(), {input.resolution, input.azimuths, input.elevations,
                                                                                      input.sunHour, input.environmentIntensity, input.atlas, input.relight})
                    if receive
                    {
                        try receive(input.output)
                    }
                }}]
        try catalog.add(target, label, bindings)
    }
}
