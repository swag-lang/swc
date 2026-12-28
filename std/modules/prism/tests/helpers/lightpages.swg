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
    const HeaderSize  = LightGrid.HeaderTexels
    const Lights      = 2_u32
    const Levels      = [8_u32, 7_u32]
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
        header.sections      = [HeaderSize, 0, 0, 0]
        header.clusterCounts = [1, 1, 1, Lights]

        let suns = [Vector3{-0.5, -1, -0.3}, Vector3{0.4, -0.8, 0.6}]
        for sun, light in suns
        {
            let direction = sun.normalized()
            let record    = cast(*Shading.LightRecord, cast(*void, ref result.texels[HeaderSize + light * 6]))
            deref record = {direction: [direction.x, direction.y, direction.z], kind: cast(u32, Shading.LightShape.Directional),
                            intensity: light == 0 ? cast(Shading.F32x3, [3, 2.8, 2.5]) : cast(Shading.F32x3, [0.3, 0.5, 1]), shadow: Shading.NoShadowView}
            let first = cast(u32, result.texels.count)
            result.header().directional[light] = [cast(u32, light), 0, 0, first]
            result.addPages(cast(u32, light), view, direction, ref random)
        }

        return result
    }

    // Adds shadows from an atlas, then five local lights in the clusters: the second directional light has two cascades, a spot has one view
    // and the other lights have one for each face of a cube that they light.
    //
    // Without `keepsPages`, the directional lights lose their pages.
    mtd addLocals(keepsPages: bool)
    {
        const FirstView = 60_u32
        const Clusters  = 160_u32
        const List      = 170_u32
        let header = .header()
        header.sections      = [HeaderSize, FirstView, Clusters, List]
        header.clusterCounts = [2, 2, 3, Lights]
        header.clusterScale  = [0, 0, 0.8, 0.1]
        header.splits[1]     = [3, 8, 0, 0]
        if not keepsPages
        {
            header.directional[0].w = 0
            header.directional[1].w = 0
        }

        // The cascades of the second light.
        let sun = Matrix4x4.createLookAt({0, 0, 0}, {0.4, -0.8, 0.6}, {0, 1, 0})
        .light(1).shadow  = 0
        .light(1).shadows = [2, 1]
        .setView(0, sun.multiplied(Matrix4x4.createOrthographic(-2, 2, -2, 2, -10, 10)))
        .setView(1, sun.multiplied(Matrix4x4.createOrthographic(-6, 6, -6, 6, -10, 10)))

        let places = [Vector3{1.5, 2, 1}, {-1, 2.5, 1}, {0.5, 1.5, -1}, {-2, 1.2, 0.5}, {2, 1, 2}]
        let shapes = [Shading.LightShape.Spot, .Point, .Rect, .Disk, .Tube]
        var view   = 2_u32
        for place, i in places
        {
            let light = .light(Lights + cast(u32, i))
            let shape = shapes[i]
            deref light = {position: [place.x, place.y, place.z, i % 2 == 0 ? 6.0_f32 : 0.0_f32], direction: [0, -1, 0], kind: cast(u32, shape), intensity: [4, 3, 2], shadow: Shading.NoShadowView,
                           cone: [2, -1], axisX: [1, 0, 0, 0.3], axisY: [0, 0, 1, shape == .Rect ? 0.6_f32 : 0.05_f32]}

            // The gain of the scattering, and a surface that emits from its two faces.
            if shape == .Disk
            {
                light.kind |= 0x100 | (cast #bit (u32, 0.5_f32) & 0xFFFF0000)
            }

            if shape == .Spot
            {
                light.shadow = view
                .setView(view, Matrix4x4.createLookAt(place, place + Vector3{0, -1, 0}, {1, 0, 0}).multiplied(Matrix4x4.createPerspective(1.8, 1, 0.1, 10)))
                view += 1
            }
            else if shape == .Point or shape == .Rect
            {
                // A rectangle has no view above it.
                light.shadow  = view
                light.shadows = [0, shape == .Point ? 0x3F_u32 : 0x3B]
                for face in 6_u32 where light.shadows.y & (1 << face)
                {
                    let sign   = (face & 1) == 0 ? 1.0_f32 : -1.0_f32
                    let toward = face < 2 ? Vector3{sign, 0, 0} : face < 4 ? Vector3{0, sign, 0} : Vector3{0, 0, sign}
                    let up     = face / 2 == 1 ? Vector3{1, 0, 0} : Vector3{0, 1, 0}
                    .setView(view, Matrix4x4.createLookAt(place, place + toward, up).multiplied(Matrix4x4.createPerspective(1.6, 1, 0.1, 10)))
                    view += 1
                }

                light.shadows.x = view - light.shadow
            }
        }

        // Each cluster has a run of the list, some without a light.
        let list = cast([*] u32, cast(*void, ref .texels[List]))
        for i in 40_u32
        {
            list[i] = Lights + i % 5
        }

        let runs = cast([*] [2] u32, cast(*void, ref .texels[Clusters]))
        for i in 12_u32
        {
            runs[i] = [i * 2, i == 7 ? 0_u32 : 1 + i % 5]
        }
    }

    private mtd light(index: u32)->*Shading.LightRecord => cast(*Shading.LightRecord, cast(*void, ref .texels[HeaderSize + index * 6]))

    // Gives a view the transform of its light, moved to its tile of the atlas: four by four of them.
    private mtd setView(index: u32, toClip: Matrix4x4)
    {
        const Side = 0.25_f32
        let x      = cast(f32, index % 4) * Side
        let y      = cast(f32, index / 4) * Side
        var toTile = Matrix4x4.createTranslation({x + Side / 2, y + Side / 2, 0.5})
        toTile.m[0, 0] = Side / 2
        toTile.m[1, 1] = Side / 2
        toTile.m[2, 2] = 0.5
        let record = cast(*Shading.ShadowView, cast(*void, ref .texels[.header().sections.y + index * 8]))
        deref record = {toView: ScreenScene.columnsOf(toClip.multiplied(toTile)), rect: [x, y, x + Side, y + Side]}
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

            for _ in TableTexels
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
