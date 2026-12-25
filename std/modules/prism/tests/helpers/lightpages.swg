#global internal

using Core, Core.Math

// The light data of a frame with two directional lights whose shadows come from pages, for the tests of the shaders that read it
// ([[Shading.ShadowPages]]).
//
// The windows of some levels leave a part of the scene out, one level has no table, and the tables leave pages without depths.
#[Swag.NoCopy]
struct LightPages
{
    texels: Array!{Shading.U32x4}
}

impl LightPages
{
    const Lights      = 2_u32
    const Levels      = [6_u32, 5_u32]
    const PoolAcross  = 4_u32     // Pages in a row of the pool.
    const PoolTexels  = PoolAcross * 128
    const MarkWords   = Lights * 16 * 128 * 128 / 32
    const RecordTexel = 200_u32     // First texel after the lists of the lights.
    const TableTexels = 128_u32 * 128 / 8

    func create(view: *const Shading.ScreenView)->LightPages
    {
        var result: #returntype
        var random: Random.Generator
        random.seedU32(17)
        result.texels.resize(RecordTexel)
        result.texels.fill(cast(Shading.U32x4, [0, 0, 0, 0]))
        let header = result.header()
        header.sections      = [15, 0, 0, 0]
        header.clusterCounts = [1, 1, 1, Lights]

        let suns = [Vector3{-0.5, -1, -0.3}, Vector3{0.4, -0.8, 0.6}]
        for sun, light in suns
        {
            let direction = sun.normalized()
            let record    = cast(*Shading.LightRecord, cast(*void, ref result.texels[15 + light * 6]))
            deref record = {direction: [direction.x, direction.y, direction.z], kind: cast(u32, Shading.LightShape.Directional),
                            intensity: light == 0 ? cast(Shading.F32x3, [3, 2.8, 2.5]) : cast(Shading.F32x3, [0.3, 0.5, 1]), shadow: Shading.NoShadowView}
            let first = cast(u32, result.texels.count)
            result.header().directional[light] = [cast(u32, light), 0, 0, first]
            result.addPages(cast(u32, light), view, direction, ref random)
        }

        return result
    }

    mtd header()->*Shading.LightDataHeader       => cast(*Shading.LightDataHeader, cast(*void, ref .texels[0]))
    mtd shadow(light: u32)->*Shading.PagedShadow => cast(*Shading.PagedShadow, cast(*void, ref .texels[.header().directional[light].w]))

    private mtd addPages(light: u32, view: *const Shading.ScreenView, direction: Vector3, random: *Random.Generator)
    {
        let eye    = Vector3{view.camera.x, view.camera.y, view.camera.z}
        let across = Vector3.cross(direction, {0, 1, 0}).normalized()
        let up     = Vector3.cross(across, direction)
        let levels = Levels[light]
        let first  = cast(u32, .texels.count)
        let size   = cast(f32, PoolTexels)
        let shadow = Shading.PagedShadow{axisX: [across.x, across.y, across.z, 0], axisY: [up.x, up.y, up.z, 0],
                                         axisZ: [direction.x / 40, direction.y / 40, direction.z / 40, 0.5],
                                         eye: [eye.x, eye.y, eye.z, view.isOrthographic() ? -0.06 : 0.015], exponent: -6, levels: cast(s32, levels), poolAcross: PoolAcross,
                                         limits: [1 / size, size, 1.5, 6], toDistance: [40, -20], offset: light == 0 ? 1.5_f32 : 3.5_f32, bias: 0.25,
                                         widest: light == 0 ? 24.0_f32 : 0.0_f32, coarser: light == 0 ? 2.0_f32 : 0.0_f32, blend: 0.3, lightRadius: light == 0 ? 0.05_f32 : 0.0_f32}
        .texels.resize(first + 9 + levels)
        deref cast(*Shading.PagedShadow, cast(*void, ref .texels[first])) = shadow
        let center = shadow.metersOf(view.camera.xyz)
        for level in cast(s32, levels)
        {
            // The window of the second level of each light starts under the camera, and one level has no page.
            let page    = shadow.pageOf(level, center)
            let shift   = level == 1 ? 0_s32 : level == 2 ? 120_s32 : 64_s32
            let corner  = page - shift
            let isEmpty = light == 1 and level == 2
            let table   = isEmpty ? Swag.U32.Max : cast(u32, .texels.count) - first
            .texels[first + 9 + cast(u32, level)] = [cast #bit (u32, corner.x), cast #bit (u32, corner.y), table, 0]
            if isEmpty
            {
                continue
            }

            for TableTexels
            {
                var words: [4] u32
                for i in words.count
                {
                    for half in 2_u32
                    {
                        let physical = random.nextU32() % (PoolAcross * PoolAcross)
                        words[i] |= (random.nextU32() % 5 == 0 ? 0_u32 : physical + 1) << (half * 16)
                    }
                }

                .texels.add([words[0], words[1], words[2], words[3]])
            }
        }
    }
}
