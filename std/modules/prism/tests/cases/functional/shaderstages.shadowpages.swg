#global private

using Core

const PageLevels = 4_u32
const PoolAcross = 2_u32               // Pages in a row of the pool.
const PoolSide   = PoolAcross * 128
const LightAt    = cast(u32, #sizeof(Shading.LightDataHeader) / 16)

struct PageLightPush
{
    lights, output: u32
}

// Finds the light of a surface in front of the camera of the test, whose footprint is that of the first level.
#[Swag.Shader.Compute(1)]
func readPageLight(push: PageLightPush)
{
    using Shading
    let pages   = ShadowPages{push.lights, LightAt}
    let surface = ShadowSurface{place: [0.5, 0.5, 0], normal: [0, 0, -1], dx: [0.015625, 0, 0], dy: [0, 0.015625, 0], depth: 1}
    var lit: F32x3
    let found   = pages.visibility!{false, false}(ref surface, 0.05, ref lit)
    writableAt!{F32x4}(push.output)[0] = withAlpha(lit, found ? 1.0_f32 : 0.0_f32)
}

// Returns the light of the surface when only the levels of the bits of `drawn` have their page. Casters cover the page of the last level,
// far above the surface, and the finer pages have none, as when they were drawn before the casters arrived.
func pageLight(drawn: u32)->f32
{
    const Size = cast(f32, PoolSide)
    let record = LightAt + cast(u32, #sizeof(Shading.PagedShadow) / 16)
    var texels: Array!{Shading.U32x4}
    texels.resize(record + PageLevels * 2)
    texels.fill(cast(Shading.U32x4, [0, 0, 0, 0]))
    deref cast(*Shading.PagedShadow, cast(*void, ref texels[LightAt])) = {axisX: [1, 0, 0, 0], axisY: [0, 1, 0, 0], axisZ: [0, 0, 1.0 / 40, 0.5],
                                                                            eye: [0, 0, -1, -0.015625], exponent: -6, levels: cast(s32, PageLevels), poolAcross: PoolAcross,
                                                                            limits: [1 / Size, Size, 1, 6], toDistance: [40, -20], bias: 0.25, widest: 24, coarser: 2, blend: 0.3,
                                                                            lightRadius: 0.05}

    // The surface is on the page zero of each level, the first entry of its table.
    var pool: Array!{f32}
    pool.resize(cast(u64, PoolSide) * PoolSide)
    pool.fill(1)
    for level in PageLevels
    {
        let corner = cast #bit (u32, -64_s32)
        texels[record + level] = [corner, corner, record + PageLevels + level - LightAt, 0]
        texels[record + PageLevels + level] = [drawn & (1 << level) ? level + 1 : 0_u32, 0, 0, 0]
    }

    for y in 128_u32
    {
        for x in 128_u32
        {
            pool[cast(u64, (PageLevels - 1) / PoolAcross * 128 + y) * PoolSide + (PageLevels - 1) % PoolAcross * 128 + x] = 0
        }
    }

    var trial: StageTrial
    trial.add(texels.toSlice())
    trial.addEmpty(#sizeof(Shading.F32x4))
    trial.addTexture(PoolSide, PoolSide, .R32Float, pool.toSlice())
    const TexturesWord = cast(u32, #offsetof(Shading.LightDataHeader.textures) / 4)
    trial.links.add({0, LightAt * 4 + cast(u32, #offsetof(Shading.PagedShadow.pool) / 4), 2})
    trial.links.add({0, TexturesWord + 2, 3})
    trial.links.add({0, TexturesWord + 3, 3})
    trial.run!{PageLightPush}({compute: Swag.Shader.of!{PageLightPush, .Compute}(readPageLight)}, {}, func(push: *PageLightPush, tables: [..] const u32)
    {
        push.lights = tables[0]
        push.output = tables[1]
    })

    let result = cast([*] const Shading.F32x4, trial.results[1].storage())
    Swag.require(result[0].w == 1, "no page holds the surface")
    return result[0].x
}

// A wide penumbra looks for its casters on a coarser page. While this page waits to be drawn, the next coarser one takes its place: the
// surface would otherwise be lit in the shape of its own page.
#test
{
    Swag.require(pageLight(0b1111) == 1, "a drawn page of the search did not decide")
    Swag.require(pageLight(0b1011) == 0, "the casters of the coarser page were ignored")
    Swag.require(pageLight(0b0011) == 1, "a surface without a page to search lost its own")
}
