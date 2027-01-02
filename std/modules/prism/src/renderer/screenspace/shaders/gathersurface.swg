#global internal
#global namespace Shading

// Keeps the diffuse light that reaches the surfaces that the rays of the gather meet, in cells of the world that last from frame to
// frame.
//
// The first ray that meets a cell in a frame claims its refresh, which a pass of its own does once the rays are traced: it lights
// the surface again and follows one more ray, up to [[GatherChain]] times, which adds the light of the cell that it meets. The
// cells so exchange every further bounce, in recesses that the probes are too far apart to see. The rays only read the cells,
// without any shadow ray: a ray that lit a cell on its way would hold back every other ray of its thread. A young cell takes several
// rays in each frame, without which the light of a new view would drift for as many frames as its cells need rays.
//
// The claims follow the table: an entry that counts those of the even frames and those of the odd ones, then two entries for each
// claim, the surface that a ray met on the cell.

const GatherCells  = 131072_u32     // Entries of the table, a power of two.
const GatherClaims = 32768_u32      // Cells that a frame may refresh.
const GatherChain  = 3_u32          // Cells that one ray may refresh,
const GatherFew    = 12.0_f32       // past the first only those with fewer frames than this,
const GatherRest   = 2_u32          // or without a refresh for this many frames.
const GatherFrames = 240.0_f32      // Most frames that a cell averages, each with one ray: fewer leave pools of light that drift.
const GatherYoung  = 64.0_f32       // Rays that a cell takes before it settles for one in each frame,
const GatherTurns  = 4_u32          // with this many passes over the claims of a frame until then.
const GatherMoved  = 4.0_f32        // The same after a placement moved,
const GatherRelit  = 1.0_f32        // and after the lighting changed.

private const CellTries   = 4_u32        // Entries that a key may take.
private const CellStale   = 64_u32       // Frames without a refresh after which a cell holds nothing.
private const CellDensity = 4.0_f32      // Cells along the spacing of the finest probes,
private const CellAngle   = 0.02_f32     // which double in size to keep this part of their distance to the eye.

// Bits of [[GatherPush.extra]].
private const CellsKept = 1_u32     // The table holds the light of the frames before.
private const OddClaims = 2_u32
const GatherTurnShift   = 2_u32     // The pass over the claims, in the bits above.

// An entry of the table, whose words are written apart: the key of its cell, the frame of its last refresh over its count of frames
// in the low eight bits, its mean light in one word, and the stamps of the lighting and of the placements that it was lit with.
struct GatherCell
{
    key, state, light, stamps: u32
}

// What a search finds for a surface.
struct GatherSlot
{
    index: u32       // `TraceNone` when no slot is free.
    entry: U32x4     // The words of a [[GatherCell]].
}

// The light of a cell, with the count of frames that it averages: zero when it holds nothing.
struct GatherLight
{
    light: F32x3
    count: f32
}

// A cell to refresh, and the surface to light.
struct GatherClaim
{
    index:   u32     // `TraceNone` when the cell has changed hands since.
    key:     u32
    surface: TraceSurface
}

impl TraceSurface
{
    // Returns the share of its light that a polished metal mirrors.
    mtd const polish()->f32 => .metallic * (1 - .roughness) * (1 - smoothstep(0.1, 0.3, .roughness))

    // Returns the share of the light that reaches a hit that it scatters: all that a metal does not mirror, and for the others the
    // diffuse part and the specular lobe, by its mean over both hemispheres, fitted over the roughness.
    //
    // That lobe is most of what a deep color reflects. A sheet also scatters the light that reaches its other face. The hit then
    // stands for that face, in proportion to that light: the surface is turned over, and the share is the color that the sheet gives
    // to the light that goes through it.
    mtd scatter(random: *TraceRandom)->F32x3
    {
        let through = .transmission.w * (1 - .metallic)
        if through > 0 and random.next() < through
        {
            .normal    = -.normal
            .geometric = -.geometric
            return .transmission.xyz
        }

        // A hit on the screen already has its diffuse reflectance, and a weight of zero. Take the Fresnel loss of the lobe alone.
        let lobe       = (0.085 - 0.068 * .roughness) * .specular
        let dielectric = .baseColor * (1 - 0.044 * .specular) + lobe
        return mix(dielectric, .baseColor, .metallic) * (1 - .polish())
    }
}

impl GatherPush
{
    mtd const traceScene()->TraceScene => {.scene, .world, .lights}

    mtd const cells()->[*] GatherCell  => Swag.Shader.coherentBuffer!{GatherCell}(TableSet, BufferTable, .extra.y)
    mtd const cell(index: u32)->U32x4  => Swag.Shader.coherentBuffer!{U32x4}(TableSet, BufferTable, .extra.y)[index]
    mtd const age(state: u32)->u32     => (.extra.z - #wrap (state >> 8)) & 0xFFFFFF
    mtd const stateOf(count: f32)->u32 => ((.extra.z & 0xFFFFFF) << 8) | cast(u32, count)
    mtd const refreshTurn()->u32       => .extra.w >> GatherTurnShift
    mtd const areClaimsOdd()->bool     => (.extra.w & OddClaims) != 0

    // Returns the size of a cell at a point of the world.
    mtd const cellSize(position: F32x3)->f32
    {
        let size = 1 / (CellDensity * .field().cascade(0).inverseSpacing)
        let far  = Swag.vecLength(position - .traceScene().frame().cameraPosition.xyz)
        return size * Swag.exp2(Swag.ceil(Swag.max(Swag.log2(far * CellAngle / size), 0)))
    }

    // Returns the key of the cell of a surface. A random shift of up to half a cell along the surface blurs the borders of the cells.
    mtd const keyOf(surface: *const TraceSurface, random: *TraceRandom)->u32
    {
        let size  = .cellSize(surface.position)
        let basis = TangentFrame.of(surface.geometric)
        var shift = basis.tangent * (random.next() - 0.5)
        shift += basis.bitangent * (random.next() - 0.5) + surface.geometric * 0.3
        let cell = cast #bit (U32x3, cast(S32x3, Swag.floor(surface.position / size + shift)))

        // The light of a cell already includes the cosine of its shading normal. Flat surfaces next to each other still share a key,
        // and the opposite lobes of a normal map do not.
        let side = cast(U32x3, Swag.Shader.roundEven(surface.geometric * 2) + 2)
        let lobe = cast(U32x3, Swag.Shader.roundEven(surface.normal * 2) + 2)
        let turn = side.x + 5 * side.y + 25 * side.z + 125 * (lobe.x + 5 * lobe.y + 25 * lobe.z)
        let key  = pcg(cell.x + #wrap pcg(cell.y + #wrap pcg(cell.z + #wrap pcg(turn + #wrap 15625 * #wrap cast #bit (u32, size)))))
        return clamp(key, 1_u32, TraceNone - 1)
    }

    // Returns the slot of a key and what it holds, after it claims a free or a stale one when there is none.
    mtd const find(key: u32)->GatherSlot
    {
        let cells       = .cells()
        var result      = GatherSlot{index: TraceNone}
        var free        = TraceNone
        var owner       = 0_u32
        var isSearching = true
        var isReserving = true
        var i           = 0_u32

        // The loop has one exit, and the table is read under conditions. llvmpipe still runs the rest of a loop that every lane has
        // left, and reads null descriptors.
        while isSearching and i < CellTries
        {
            let index     = (key + #wrap i) & (GatherCells - 1)
            let seen      = Swag.Shader.atomicAdd(ref cells[index].key, 0)
            var isSettled = seen != TraceNone
            i += 1
            if isSettled
            {
                result.entry = .cell(index)
                isSettled    = result.entry.x == seen
            }

            if not isSettled or result.entry.x == key
            {
                result.index = isSettled ? index : TraceNone
                isReserving  = false
                isSearching  = false
            }
            else
            {
                if free == TraceNone and (result.entry.x == 0 or .age(result.entry.y) > CellStale)
                {
                    free  = index
                    owner = result.entry.x
                }

                // A key is replaced in place, and never removed during the life of a table. No later entry can hold this key past a
                // slot that was never used.
                isSearching = result.entry.x != 0
            }
        }

        if isReserving and free != TraceNone
        {
            // Reserve the slot before its state is set. The other lanes use the light without a cell meanwhile, and do not wait for
            // this one.
            let found = Swag.Shader.atomicCompareExchange(ref cells[free].key, owner, TraceNone)
            if found == owner
            {
                cells[free].state  = ((.extra.z - #wrap 1) & 0xFFFFFF) << 8
                cells[free].light  = 0
                cells[free].stamps = 0
                Swag.Shader.memoryBarrier(.Buffer)
                Swag.Shader.atomicExchange(ref cells[free].key, key)
            }

            if found == owner or found == key
            {
                result.entry = .cell(free)
                result.index = free
            }
        }

        return result
    }

    mtd const lightOf(entry: U32x4)->GatherLight
    {
        let isKept = (.extra.w & CellsKept) != 0 and .age(entry.y) <= CellStale
        return {unpackLight(entry.z), isKept ? cast(f32, entry.y & 0xFF) : 0.0_f32}
    }

    // Claims the refresh of a cell for a ray that met a surface on it.
    //
    // One ray of a frame wins a cell. A frame with more claims than [[GatherClaims]] leaves the others to the next one.
    mtd const claim(slot: *const GatherSlot, count: f32, surface: *const TraceSurface)
    {
        let cells   = .cells()
        let old     = slot.entry.y
        let claimed = .stateOf(count)
        if Swag.Shader.atomicCompareExchange(ref cells[slot.index].state, old, claimed) != old
        {
            return
        }

        let index = .areClaimsOdd() ? Swag.Shader.atomicAdd(ref cells[GatherCells].state, 1) : Swag.Shader.atomicAdd(ref cells[GatherCells].key, 1)
        if index >= GatherClaims
        {
            // A cell without a place in the queue keeps its age.
            Swag.Shader.atomicCompareExchange(ref cells[slot.index].state, claimed, old)
            return
        }

        let queue = Swag.Shader.coherentBuffer!{U32x4}(TableSet, BufferTable, .extra.y)
        let at    = GatherCells + 1 + index * 2
        let place = cast #bit (U32x3, surface.position)
        queue[at]     = [place.x, place.y, place.z, slot.index]
        queue[at + 1] = [packDirection(surface.normal), packDirection(surface.geometric), .extra.z, slot.entry.x]
    }

    // Returns how many claims this frame has.
    mtd const claimCount()->u32
    {
        let counts = .cell(GatherCells)
        return Swag.min(.areClaimsOdd() ? counts.y : counts.x, GatherClaims)
    }

    mtd const claimed(index: u32)->GatherClaim
    {
        let at     = GatherCells + 1 + index * 2
        let first  = .cell(at)
        let second = .cell(at + 1)
        var result = GatherClaim{index: first.w, key: second.w}
        result.surface.position  = cast #bit (F32x3, first.xyz)
        result.surface.normal    = unpackDirection(second.x)
        result.surface.geometric = unpackDirection(second.y)
        if second.z != .extra.z or first.w >= GatherCells or .cell(first.w).x != second.w
        {
            result.index = TraceNone
        }

        return result
    }
}
