#global internal

using Core

// What the rays of the final gather read, in the order of the descriptors of [[StageTrial.run]].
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
    traced:      TracedTrial
    reflectance: Array!{Shading.F32x4}
    lengths:     Array!{Shading.F32x4}
    proposals:   Array!{u8}
    cells:       Array!{u8}
}

impl GatherInputs
{
    private func create(device: *CpuDevice, layers: TracedLayers, materialFactors = false, studio = false, emitters = false, sheets = false)->GatherInputs
    {
        const CellBytes = (Shading.GatherCells + 1 + 2 * Shading.GatherClaims) * 16_u64
        var result = GatherInputs{gather: GatherScene.create(), probes: ProbeScene.create(false, isCentered: true), traced: TracedTrial.create(device, layers, materialFactors, studio: studio, emitters: emitters, sheets: sheets)}
        var random: Random.Generator
        for _ in result.gather.scene.depth.count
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
    private mtd const addTo(trial: *StageTrial)
    {
        const Width  = ScreenScene.Width
        const Height = ScreenScene.Height
        let views:     [1] Shading.ScreenView = [.gather.scene.view]
        let constants: [1] Shading.ProbeConstants     = [.probes.constant]
        let none:      [1] Shading.F32x4      = [[0, 0, 0, 0]]
        var random:    Random.Generator
        random.seedU32(1)
        trial.device = .traced.device
        trial.add(views)
        trial.add(constants)
        trial.add(.probes.data.toSlice())
        trial.add(.cells.toSlice())
        trial.addTexture(Width, Height, .R32Float, .gather.scene.depth.toSlice())
        trial.addTexture(Width, Height, .Rgba32Float, .gather.scene.normals.toSlice())
        trial.addTexture(Width, Height, .Rgba32Float, .reflectance.toSlice())
        if .proposals.count == 0
        {
            trial.addTexture(1, 1, .Rgba32Float, none)
        }
        else
        {
            trial.addTexture(GatherScene.Width, GatherScene.TilesY * 10, .Rgba32Float, .proposals.toSlice())
        }

        trial.addTexture(GatherScene.Width, GatherScene.Height, .Rgba32Float, .gather.atlas.toSlice())
        trial.addTexture(Width, Height, .Rgba32Float, .lengths.toSlice())
        .probes.addAtlases(trial, ref random)
        for table, i in [GatherTable.Irradiance, .Visibility]
        {
            trial.links.add({1, cast(u32, ProbeScene.Atlases + i), cast(u32, table)})
        }

        trial.links.add({1, cast(u32, ProbeScene.Atlases + 3), cast(u32, GatherTable.Data)})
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

// The rays of the gather and the refresh of the cells that they claim, over a few frames: the first has no light in its cells.
#test
{
    for kind in 6_u32
    {
        let hasTop = kind & 1 != 0
        let device = TracedTrial.open(hasTop)
        defer CpuDevice.close(device)
        const Layers: [3] TracedLayers = [.None, .Stacks, .Signs]
        var inputs = GatherInputs.create(device, Layers[kind / 2])
        inputs.placeReceivers()
        for frame in 10_u32 to 12
        {
            let flags = ((frame & 1) * 2) | (frame == 10 ? 0_u32 : 1)
            var trial: StageTrial
            inputs.addTo(ref trial)
            trial.addImage(GatherScene.Width, GatherScene.Height, .Rgba32Float)
            trial.run!{Shading.GatherPush}(ScreenSpaceLighting.gatherShaders(false, false, hasTop), inputs.push(frame, flags), func(push, tables) => GatherInputs.fill(push, tables), [GatherScene.TilesX, GatherScene.TilesY, 1])

            let words = cast([*] const u32, trial.results[3].toSlice().buffer)
            let claims = words[Shading.GatherCells * 4 + (flags >> 1)]
            Swag.require(claims > 60, Format.toString("% claims", claims))
            var lit: u32
            for texel in Swag.makeSlice(cast([*] const Shading.F32x4, trial.results[4].toSlice().buffer), GatherScene.Width * GatherScene.Height)
            {
                lit += texel.w > 0 and texel.x > 0.01 ? 1 : 0
            }

            Swag.require(lit > 400, Format.toString("% texels of the atlas have light", lit))

            inputs.cells.clear()
            inputs.cells.add(trial.results[3].toSlice())
            var next: StageTrial
            inputs.addTo(ref next)
            next.addImage(GatherScene.Width, GatherScene.Height, .Rgba32Float)
            next.run!{Shading.GatherPush}(ScreenSpaceLighting.gatherShaders(false, true, hasTop), inputs.push(frame, flags), func(push, tables) => GatherInputs.fill(push, tables), [Shading.GatherClaims / 64, 1, 1])
            let made = countCells(next.results[3].toSlice())
            Swag.require(made.cells > 60 and made.count >= made.cells and made.light > 20, Format.toString("% cells with the light %", made.cells, made.light))
            inputs.cells.clear()
            inputs.cells.add(next.results[3].toSlice())
        }
    }
}

// The gather of a scene without glass, then of one whose surfaces all stop the rays, is the one of the widest shader.
#test
{
    for kind in 4_u32
    {
        let hasTop = kind & 1 != 0
        let device = TracedTrial.open(hasTop)
        defer CpuDevice.close(device)
        device.useThreadPool(false)     // The cells depend on the order of the rays that claim them.
        var inputs = GatherInputs.create(device, kind < 2 ? .Cutouts : .Opaque)
        inputs.placeReceivers()
        let stage     = ScreenSpaceLighting.gatherStage(false, hasTop, inputs.traced.renderer.rayScene.traceMaterials)
        let widest    = ScreenSpaceLighting.gatherShaders(false, false, hasTop)
        var images: [2] Array!{u8}
        Swag.require(stage.text != widest.compute.text)
        for i in 2
        {
            var trial: StageTrial
            inputs.addTo(ref trial)
            trial.addImage(GatherScene.Width, GatherScene.Height, .Rgba32Float)
            trial.run!{Shading.GatherPush}(i == 0 ? stage.sources() : widest, inputs.push(10, 0), func(push, tables) => GatherInputs.fill(push, tables), [GatherScene.TilesX, GatherScene.TilesY, 1])
            images[i].add(trial.results[4].toSlice())
        }

        Swag.require(images[0].toSlice() == images[1].toSlice())
    }
}

// Constant surfaces keep the same samples and refreshed cells with either shader, including diffuse sheets and mesh emitters.
#test
{
    for kind in 12_u32
    {
        let hasTop = (kind & 1) != 0
        let studio = (kind & 2) != 0
        let emitters = kind >= 4
        let sheets = kind >= 8
        let device = TracedTrial.open(hasTop)
        defer CpuDevice.close(device)
        device.useThreadPool(false)
        var inputs = GatherInputs.create(device, .Opaque, materialFactors: true, studio: studio, emitters: emitters, sheets: sheets)
        let scene = ref inputs.traced.renderer.rayScene
        Swag.require(scene.frame.environment.x == (studio ? 1 : 0))
        Swag.require((scene.frame.counts.x != 0) == emitters)
        Swag.require(scene.hasDiffuseSheets == sheets)
        Swag.require(emitters ? GlobalIllumination.emitterFactorTrace(scene) : GlobalIllumination.factorTrace(scene))
        inputs.placeReceivers()
        var referenceImage, referenceCells: Array!{u8}
        for factors in [false, true]
        {
            inputs.cells.fill(0)
            var gather: StageTrial
            inputs.addTo(ref gather)
            gather.addImage(GatherScene.Width, GatherScene.Height, .Rgba32Float)
            let trace = ScreenSpaceLighting.gatherStage(false, hasTop, scene.traceMaterials, factors: factors and not emitters, emitterFactors: factors and emitters)
            gather.run!{Shading.GatherPush}(trace.sources(), inputs.push(10, 0), func(push, tables) => GatherInputs.fill(push, tables),
                                          [GatherScene.TilesX, GatherScene.TilesY, 1])

            inputs.cells.clear()
            inputs.cells.add(gather.results[3].toSlice())
            var refresh: StageTrial
            inputs.addTo(ref refresh)
            refresh.addImage(GatherScene.Width, GatherScene.Height, .Rgba32Float)
            let light = ScreenSpaceLighting.gatherStage(true, hasTop, scene.traceMaterials, factors: factors and not emitters, emitterFactors: factors and emitters)
            refresh.run!{Shading.GatherPush}(light.sources(), inputs.push(10, 0), func(push, tables) => GatherInputs.fill(push, tables),
                                            [Shading.GatherClaims / 64, 1, 1])

            if factors
            {
                Swag.require(referenceImage.toSlice() == gather.results[4].toSlice())
                Swag.require(referenceCells.toSlice() == refresh.results[3].toSlice())
                Swag.require(trace.text != ScreenSpaceLighting.gatherStage(false, hasTop, scene.traceMaterials).text)
            }
            else
            {
                Swag.require(countCells(refresh.results[3].toSlice()).cells > 60)
                referenceImage.add(gather.results[4].toSlice())
                referenceCells.add(refresh.results[3].toSlice())
            }
        }
    }
}

impl GatherInputs
{
    // Places the receivers of the rays.
    private mtd placeReceivers()
    {
        var trial: StageTrial
        .addTo(ref trial)
        trial.addImage(GatherScene.Width, GatherScene.TilesY * 10, .Rgba32Float)
        trial.run!{Shading.GatherPush}(ScreenSpaceLighting.GatherPlaceShaders, .push(0, 0), func(push: *Shading.GatherPush, tables: [..] const u32)
        {
            GatherInputs.fill(push, tables)
            push.params.x = tables[cast(u32, GatherTable.Atlas)]
            push.extra    = [0, 0, 100, cast #bit (u32, 0.05_f32)]
            push.history  = [push.history.x, push.pass.y, 0, Shading.GatherHistoryValid]
        }, [GatherScene.TilesX, GatherScene.TilesY, 1])
        .proposals.add(trial.results[4].toSlice())
    }
}

// The two diagnostics of the probes: what the distances tell, then the same against rays.
#test
{
    for hasTop in [false, true]
    {
        let device = TracedTrial.open(hasTop)
        defer CpuDevice.close(device)
        let inputs = GatherInputs.create(device, .None)
        for checked in 2_u32 to 3
        {
            var trial: StageTrial
            inputs.addTo(ref trial)
            trial.addImage(ScreenScene.Width, ScreenScene.Height, .Rgba16Float)
            var push = inputs.push(0, 0)
            push.params.z = checked
            trial.run!{Shading.GatherPush}(ScreenSpaceLighting.gatherShaders(true, false, hasTop), push, func(push: *Shading.GatherPush, tables: [..] const u32)
            {
                let view = push.params.z
                GatherInputs.fill(push, tables)
                push.params = [push.params.z, push.history.y, view, 0]
            }, [ScreenScene.Width / 8, ScreenScene.Height / 8, 1])

            var seen, hidden: u32
            for texel in Swag.makeSlice(cast([*] const Shading.F32x4, trial.results[4].toSlice().buffer), ScreenScene.Width * ScreenScene.Height)
            {
                seen   += texel.z > 0.5 ? 1 : 0
                hidden += texel.x > 0.1 ? 1 : 0
            }

            Swag.require(seen > 200 and hidden > 100, Format.toString("view %: % and %", checked, seen, hidden))
        }
    }
}
