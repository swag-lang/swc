#global internal

using Core

// What the rays of the final gather read, in the order of the descriptors of [[ShaderTwins.compare]].
private enum GatherTable: u32
{
    View
    Volume
    Data
    Cells
    Depth
    Normals
    Reflectance
    Proposals
    Previous
    Lengths
    Irradiance
    Visibility
    Atlas
}

#[Swag.NoCopy]
private struct GatherInputs
{
    gather:      GatherScene
    probes:      ProbeScene
    traced:      TracedTwins
    reflectance: Array!{Shading.F32x4}
    lengths:     Array!{Shading.F32x4}
    proposals:   Array!{u8}
    cells:       Array!{u8}
}

impl GatherInputs
{
    private func create(device: *CpuDevice, layers: TwinLayers)->GatherInputs
    {
        const CellBytes = (Shading.GatherCells + 1 + 2 * Shading.GatherClaims) * 16_u64
        var result = GatherInputs{gather: GatherScene.create(), probes: ProbeScene.create(false, isCentered: true), traced: TracedTwins.create(device, layers)}
        var random: Random.Generator
        for result.gather.scene.depth.count
        {
            // Some materials do not take the light of a hit on the screen, and some receivers have a settled light.
            let isKept = random.nextF32() < 0.9
            result.reflectance.add([random.nextF32(), random.nextF32(), random.nextF32(), isKept ? 1.0_f32 : 0.5])
            result.lengths.add([random.nextF32(0, 100), 0, random.nextF32() < 0.3 ? 0.5_f32 : 0.0_f32, random.nextF32() < 0.5 ? 0.0_f32 : 0.2])
        }

        result.cells.resize(CellBytes)
        result.cells.fill(0)
        return result
    }

    // Adds what every pass reads. `cells` and `proposals` are empty until a pass has made them.
    private mtd const addTo(twins: *ShaderTwins)
    {
        const Width  = ScreenScene.Width
        const Height = ScreenScene.Height
        let views:     [1] Shading.ScreenView = [.gather.scene.view]
        let constants: [1] GpuProbeVolume     = [.probes.constant]
        let none:      [1] Shading.F32x4      = [[0, 0, 0, 0]]
        var random:    Random.Generator
        twins.device = .traced.device
        twins.add(views)
        twins.add(constants)
        twins.add(.probes.data.toSlice())
        twins.add(.cells.toSlice())
        twins.addTexture(Width, Height, .R32Float, .gather.scene.depth.toSlice())
        twins.addTexture(Width, Height, .Rgba32Float, .gather.scene.normals.toSlice())
        twins.addTexture(Width, Height, .Rgba32Float, .reflectance.toSlice())
        if .proposals.count == 0
        {
            twins.addTexture(1, 1, .Rgba32Float, none)
        }
        else
        {
            twins.addTexture(GatherScene.Width, GatherScene.TilesY * 10, .Rgba32Float, .proposals.toSlice())
        }

        twins.addTexture(GatherScene.Width, GatherScene.Height, .Rgba32Float, .gather.atlas.toSlice())
        twins.addTexture(Width, Height, .Rgba32Float, .lengths.toSlice())
        .probes.addAtlases(twins, ref random)
        for table, i in [GatherTable.Irradiance, .Visibility]
        {
            twins.links.add({1, cast(u32, ProbeScene.Atlases + i), cast(u32, table)})
        }

        twins.links.add({1, cast(u32, ProbeScene.Atlases + 3), cast(u32, GatherTable.Data)})
    }

    // Returns the constants of a pass, whose descriptors [[fill]] gives.
    private mtd const push(frame, flags: u32)->Shading.GatherPush
    {
        let trace = ref .traced.trace
        return {trace.geometry, trace.world, trace.lights, params: [0, 1, 0, 0], extra: [0, 0, frame, flags]}
    }

    private func fill(push: *Shading.GatherPush, tables: [..] const u32)
    {
        func at(tables: [..] const u32, table: GatherTable)->u32 => tables[cast(u32, table)]
        push.pass      = [at(tables, .View), at(tables, .Depth), at(tables, .Normals), at(tables, .Volume)]
        push.params    = [at(tables, .Proposals), 1, at(tables, .Data), at(tables, .Lengths)]
        push.extra.x   = at(tables, .Reflectance)
        push.extra.y   = at(tables, .Cells)
        push.history.x = at(tables, .Previous)
        push.history.y = at(tables, .Atlas)
    }
}

// Counts what the cells hold.
private struct CellCount
{
    cells: u32     // Those with light.
    count: u64     // Frames of them all.
    light: f64     // Sum of their light.
}

private func countCells(bytes: [..] const u8)->CellCount
{
    var result: CellCount
    for cell in Swag.makeSlice(cast([*] const Shading.GatherCell, bytes.buffer), Shading.GatherCells) where cell.state & 0xFF != 0
    {
        let light = Shading.unpackLight(cell.light)
        result.cells += 1
        result.count += cell.state & 0xFF
        result.light += light.x + light.y + light.z
    }

    return result
}

private func requireNear(left, right: f64, share: f64, what: string, frame: u32)
{
    Swag.require(Math.abs(left - right) <= share * Math.max(left, right), Format.toString("% of the frame %: % in GLSL, % in Swag", what, frame, left, right))
}

// The rays of the gather and the refresh of the cells that they claim, over a few frames: the first has no light in its cells.
#test
{
    for kind in 6_u32
    {
        let hasTop = kind & 1 != 0
        let device = TracedTwins.open(hasTop)
        defer CpuDevice.close(device)
        const Layers: [3] TwinLayers = [.None, .Stacks, .Signs]
        var inputs = GatherInputs.create(device, Layers[kind / 2])
        inputs.placeReceivers()
        for frame in 10_u32 to 12
        {
            let flags = ((frame & 1) * 2) | (frame == 10 ? 0_u32 : 1)
            var twins: ShaderTwins
            inputs.addTo(ref twins)
            twins.addImage(GatherScene.Width, GatherScene.Height, .Rgba32Float)
            twins.tolerance = 2e-3
            twins.strays    = kind / 2 == 2 ? 4 : 24
            twins.skipped   = 1 << 3     // The claims are in any order.
            let glsl = ScreenSpaceLighting.gatherSource(false, hardware: hasTop)
            twins.compare!{Shading.GatherPush}(ScreenSpaceLighting.gatherShaders(glsl, false, false, hasTop), inputs.push(frame, flags), func(push, tables) => GatherInputs.fill(push, tables), [GatherScene.TilesX, GatherScene.TilesY, 1])

            // Each language claims the same count of cells.
            var claims: [2] f64
            for language in 2
            {
                let runs  = language == 0 ? ref twins.glsl : ref twins.swag
                let words = cast([*] const u32, runs[3].toSlice().buffer)
                claims[language] = words[Shading.GatherCells * 4 + (flags >> 1)]
            }

            Swag.require(claims[0] > 60, Format.toString("% claims", claims[0]))
            requireNear(claims[0], claims[1], 0.03, "the claims", frame)
            var lit: u32
            for texel in Swag.makeSlice(cast([*] const Shading.F32x4, twins.swag[4].toSlice().buffer), GatherScene.Width * GatherScene.Height)
            {
                lit += texel.w > 0 and texel.x > 0.01 ? 1 : 0
            }

            Swag.require(lit > 400, Format.toString("% texels of the atlas have light", lit))

            // Both languages refresh the cells that the GLSL claims. A cell takes the light of others that another lane can refresh first.
            inputs.cells.clear()
            inputs.cells.add(twins.glsl[3].toSlice())
            var next: ShaderTwins
            inputs.addTo(ref next)
            next.addImage(GatherScene.Width, GatherScene.Height, .Rgba32Float)
            next.tolerance = 2e-3
            next.skipped   = 1 << 3
            let refresh = ScreenSpaceLighting.gatherSource(false, false, true, hasTop)
            next.compare!{Shading.GatherPush}(ScreenSpaceLighting.gatherShaders(refresh, false, true, hasTop), inputs.push(frame, flags), func(push, tables) => GatherInputs.fill(push, tables), [Shading.GatherClaims / 64, 1, 1])
            let left  = countCells(next.glsl[3].toSlice())
            let right = countCells(next.swag[3].toSlice())
            Swag.require(left.cells > 60 and left.light > 20, Format.toString("% cells with the light %", left.cells, left.light))
            requireNear(left.cells, right.cells, 0.03, "the cells", frame)
            requireNear(left.count, right.count, 0.03, "the counts", frame)

            // The coverage of a blend is a draw that the last bit of a ray changes, and few cells have light yet.
            requireNear(left.light, right.light, kind / 2 != 1 ? 0.03 : 0.15, "the light", frame)
            inputs.cells.clear()
            inputs.cells.add(next.glsl[3].toSlice())
        }
    }
}

impl GatherInputs
{
    // Places the receivers of the rays.
    private mtd placeReceivers()
    {
        var twins: ShaderTwins
        .addTo(ref twins)
        twins.addImage(GatherScene.Width, GatherScene.TilesY * 10, .Rgba32Float)
        twins.tolerance = 2e-3
        twins.compare!{Shading.GatherPush}({glslCompute: ScreenSpaceLighting.gatherSource(false, true), swagCompute: ScreenSpaceLighting.swagOf("gatherplace.comp"), name: "gatherplace.comp"}, .push(0, 0), func(push: *Shading.GatherPush, tables: [..] const u32)
        {
            GatherInputs.fill(push, tables)
            push.params.x = tables[cast(u32, GatherTable.Atlas)]
            push.extra    = [0, 0, 100, cast #bit (u32, 0.05_f32)]
            push.history  = [push.history.x, push.pass.y, 0, Shading.GatherHistoryValid]
        }, [GatherScene.TilesX, GatherScene.TilesY, 1])
        .proposals.add(twins.glsl[4].toSlice())
    }
}

// The two diagnostics of the probes: what the distances tell, then the same against rays.
#test
{
    for hasTop in [false, true]
    {
        let device = TracedTwins.open(hasTop)
        defer CpuDevice.close(device)
        let inputs = GatherInputs.create(device, .None)
        for checked in 2_u32 to 3
        {
            var twins: ShaderTwins
            inputs.addTo(ref twins)
            twins.addImage(ScreenScene.Width, ScreenScene.Height, .Rgba16Float)
            twins.tolerance = 2e-3
            twins.strays    = 24
            let glsl = ScreenSpaceLighting.gatherSource(true)
            var push = inputs.push(0, 0)
            push.params.z = checked
            twins.compare!{Shading.GatherPush}(ScreenSpaceLighting.gatherShaders(glsl, true, false, hasTop), push, func(push: *Shading.GatherPush, tables: [..] const u32)
            {
                let view = push.params.z
                GatherInputs.fill(push, tables)
                push.params = [push.params.z, push.history.y, view, 0]
            }, [ScreenScene.Width / 8, ScreenScene.Height / 8, 1])

            var seen, hidden: u32
            for texel in Swag.makeSlice(cast([*] const Shading.F32x4, twins.swag[4].toSlice().buffer), ScreenScene.Width * ScreenScene.Height)
            {
                seen   += texel.z > 0.5 ? 1 : 0
                hidden += texel.x > 0.1 ? 1 : 0
            }

            Swag.require(seen > 200 and hidden > 100, Format.toString("view %: % and %", checked, seen, hidden))
        }
    }
}
