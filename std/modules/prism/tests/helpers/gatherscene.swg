#global #[Swag.StrictSafety]
#global internal

using Core

// The scene behind the tests of the final gather: probes that stand on its surfaces, with the light of their directions.
#[Swag.NoCopy]
struct GatherScene
{
    scene:   ScreenScene
    records: Array!{Shading.F32x4}
    light:   Array!{Shading.F32x4}
}

impl GatherScene
{
    const Spacing = 16_u32
    const TilesX  = ScreenScene.Width / Spacing + 1
    const TilesY  = ScreenScene.Height / Spacing + 1
    const Width   = TilesX * 4     // Of the records.
    const Height  = TilesY * 3
    const LightWidth  = TilesX * 16
    const LightHeight = TilesY * 16

    func create(seed = 0_u32)->GatherScene
    {
        var result = GatherScene{scene: ScreenScene.create()}
        var random: Random.Generator
        if seed != 0
        {
            random.seedU32(seed)
        }

        result.records.resize(cast(u64, Width) * Height)
        for _ in cast(u64, LightWidth) * LightHeight
        {
            // Some directions have no ray, and some rays reach the sky.
            let kind     = random.nextF32()
            let distance = kind < 0.3 ? -1.0_f32 : (kind < 0.4 ? 60000.0_f32 : random.nextF32(0, 3))
            result.light.add([random.nextF32(), random.nextF32(), random.nextF32(), distance])
        }

        for tile in TilesX * TilesY
        {
            // Some tiles have less than four probes.
            for slot in tile % 6 == 0 ? 2_u32 : 4_u32
            {
                result.addProbe(tile, slot, ref random)
            }
        }

        return result
    }

    private mtd addProbe(tile, slot: u32, random: *Random.Generator)
    {
        let x     = Math.min(tile % TilesX * 16 + random.nextU32() % 16, ScreenScene.Width - 1)
        let y     = Math.min(tile / TilesX * 16 + random.nextU32() % 16, ScreenScene.Height - 1)
        let depth = .scene.depth[y * ScreenScene.Width + x]
        if depth >= 1
        {
            return
        }

        let view      = ref .scene.view
        let world     = view.worldPosition(Shading.texelCenter([cast(s32, x), cast(s32, y)], view.viewport.xy), depth)
        let normal    = Shading.decodeOctahedral(.scene.normals[y * ScreenScene.Width + x].xy)
        let footprint = 2 * view.spread(view.linearDepth(depth)) / (Math.abs(view.projection.y) * view.viewport.y)
        .put(tile, slot, 0, [world.x, world.y, world.z, 1])
        .put(tile, slot, 1, [normal.x, normal.y, normal.z, random.nextF32(0.9, 1.1)])
        .put(tile, slot, 2, [cast(f32, x), cast(f32, y), footprint, view.linearDepth(depth)])
    }

    private mtd put(tile, slot, row: u32, value: Shading.F32x4)
    {
        .records[(tile / TilesX * 3 + row) * Width + tile % TilesX * 4 + slot] = value
    }
}
