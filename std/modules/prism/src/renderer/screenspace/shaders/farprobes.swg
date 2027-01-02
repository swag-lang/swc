#global internal
#global namespace Shading

// Keeps the light that comes from far away in probes of the world that last from frame to frame.
//
// A ray that finds a small bright place at the end of a room finds it once in many frames, and the light of the surface then flickers.
// From one place of the room to the next, this distant light hardly changes: each probe of the screen shares it with its neighbors
// through the eight far probes around it. Its own rays stop after a short way, which brings what is near, and take the rest there.
//
// The far probes stand on a grid of the world, whose cells double in size with the distance to the eye. Only those around a probe of
// the screen exist. A table finds them by their place on the grid, and the place in the table is also that of their light. A frame
// traces the new ones, then again those that have waited the longest, within a budget. Their rays start past the cells around them,
// since the rays of the screen already bring what is there.
//
// The buffer holds the counters, the table, the list of the tiles of 64 rays to trace, then three maps for each probe: the light of its
// rays, the same once shared with its neighbors and averaged, and the mean distance of its hits, where the back of a surface counts as
// zero.

const FarLevels     = 4_u32
const FarCell       = 1.0416667_f32     // Side of the cells of the first level, in meters,
const FarReach      = 25.0_f32          // and how far from the eye it goes.
const FarHeader     = 16_u32            // Words of the counters: one for each of four frames, of the probes in use, those traced whole and the tiles.
const FarEntryWords = 4_u32             // Key, frame of the last use, frame of the last trace or zero, then eight bits of the stamp of the lighting, eight of that of the placements and the count of whole traces.

private const FarTries     = 8_u32      // Entries that a key may take.
private const FarKept      = 8_u32      // Frames that a probe outlives its last use.
private const FarRadius    = 1.5_f32    // Of the sphere where the rays of two places meet, over the start of the rays.
private const FarFront      = 0.25_f32  // Part of a cell before a surface where a probe starts to light it.
private const FarLeastShare = 0.05_f32  // Least share of the probes around a point that light it.
const FarHitAngle   = 0.2_f32   // Angle under which a neighbor sees the same place.

// Most traces that a probe averages. An average of few turns of the places of its rays would rise each time that one of them finds a
// small light, then fall until the next turn, and every surface around the probe would pulse with it.
const FarAverage = 8 * GatherCycle
const FarLiveCount  = 0_u32
const FarWholeCount = 4_u32
const FarTileCount  = 8_u32

// Bits of the tiles of the list, over the place of the probe.
const FarPlaceBits = 20_u32
const FarTileMask  = 255_u32
const FarCoarse    = 1_u32 << 28     // One tile covers the whole map.
const FarFirst     = 1_u32 << 29     // The light that the probe holds no longer counts.

// Bits of `meter.z` of [[GatherPush]].
const FarTracing = 1_u32 << 16     // The pass traces the far probes instead of those of the screen.

// The far probes of a view.
struct FarProbes
{
    buffer: u32
    slots:  u32     // Entries of the table, a power of two.
    texels: u32     // Directions along each side of a map.
    budget: u32     // Probes that a frame traces whole.
    frame:  u32
}

// A tile of 64 rays.
struct FarTile
{
    slot:     u32     // `FarNone` past the end of the list.
    index:    u32     // Of the tile in the map.
    step:     u32     // Texels of the map along each side of a ray.
    isFirst:  bool
    position: F32x3   // Of the probe,
    start:    f32     // and distance to it where its rays start.
    inside:   F32x2   // Place of the rays in their texels.
}

// What the far probes say about a ray.
struct FarLight
{
    reach:    f32       // Of the ray, before this light. Zero when it must go on alone.
    light:    F32x3
    distance: f32
}

const FarNone   = 0xFFFFFFFF_u32
const FarGroups = 128_u32     // Groups of a pass over the tiles, along its first axis.

// Returns the point of the map whose direction this is, the reverse of [[gatherDirection]].
func gatherMapPoint(direction: F32x3)->F32x2
{
    let a      = Swag.abs(direction)
    let radius = Swag.sqrt(Swag.max(1 - a.z, 0))
    let across = radius * Swag.atan2(a.y, Swag.max(a.x, 1e-12)) * (2 / Pi)
    var place: F32x2 = [radius - across, across]
    if direction.z < 0
    {
        place = [1 - place.y, 1 - place.x]
    }

    return cast(F32x2, [direction.x < 0 ? -place.x : place.x, direction.y < 0 ? -place.y : place.y]) * 0.5 + 0.5
}

impl GatherPush
{
    mtd const farProbes()->FarProbes => {.meter.y, 1_u32 << (.meter.z & 31), (.meter.z >> 8) & 255, .meter.w, .extra.z}
    mtd const hasFarProbes()->bool   => .meter.y != 0
    mtd const isFarTrace()->bool     => (.meter.z & FarTracing) != 0

    // Returns the stamps of the placements and of the lighting.
    mtd const stamps()->u32
    {
        let constants  = .field().constants()
        let placements = mixBits(constants.schedule.y)
        let lighting   = mixBits(cast #bit (u32, constants.params.w) ^ mixBits(cast #bit (u32, constants.params.z)))
        return (placements & 0xFFFF) | (lighting << 16)
    }
}

impl FarProbes
{
    mtd const words()->[*] u32         => Swag.Shader.coherentBuffer!{u32}(TableSet, BufferTable, .buffer)
    mtd const maps()->[*] u32          => writableAt!{u32}(.buffer)
    mtd const entry(slot: u32)->u32    => FarHeader + slot * FarEntryWords
    mtd const mapTexels()->u32         => .texels * .texels
    mtd const mapTiles()->u32          => .mapTexels() / 64
    mtd const listAt(index: u32)->u32  => FarHeader + .slots * FarEntryWords + index
    mtd const listSize()->u32          => .slots + .budget * .mapTiles()
    mtd const counter(kind, frame: u32)->u32 => kind + (frame & 3)

    // Returns the word of a texel of a map: 0 for the light of the rays, 1 for the light once shared, 2 for the distance.
    mtd const texelAt(map, slot, texel: u32)->u32
    {
        return FarHeader + .slots * (FarEntryWords + 2) + (map * .slots + slot) * .mapTexels() + texel
    }

    // Returns the texel of the map that a direction crosses.
    mtd const texelOf(direction: F32x3)->u32
    {
        let place = Swag.min(cast(U32x2, gatherMapPoint(direction) * cast(f32, .texels)), .texels - 1)
        return place.y * .texels + place.x
    }

    // Returns the level of the grid around a point, `FarLevels` past the last one. `dither`, from zero to one, blurs the limits.
    func levelOf(position, eye: F32x3, dither: f32)->u32
    {
        let away   = Swag.abs(position - eye)
        let most   = Swag.max(away.x, Swag.max(away.y, away.z))
        var level  = 0_u32
        var reach  = FarReach - FarCell * (1 + 2 * dither)
        for _ in FarLevels
        {
            if most > reach
            {
                level += 1
                reach *= 2
            }
        }

        return level
    }

    func cellSize(level: u32)->f32 => FarCell * cast(f32, 1_u32 << level)

    // Returns the distance where the rays of a probe start.
    func startOf(size: f32)->f32 => size * 1.7320508

    // Returns the key of a cell. Cells far enough from each other to never be in use together share it.
    func keyOf(cell: S32x3, level: u32)->u32
    {
        let at = cast #bit (U32x3, cell)
        return ((at.x & 1023) | ((at.y & 511) << 10) | ((at.z & 1023) << 19) | (level << 29)) + 1
    }

    // Returns the cell of a key, the nearest one to the eye.
    func cellOf(key: u32, eye: F32x3)->S32x3
    {
        let word: U32x3 = [(key - 1) & 1023, ((key - 1) >> 10) & 511, ((key - 1) >> 19) & 1023]
        let size        = FarProbes.cellSize((key - 1) >> 29)
        let near        = cast(S32x3, Swag.floor(eye / size))
        let span: S32x3 = [1024, 512, 1024]
        let ahead       = (cast(S32x3, word) - near) & (span - 1)
        return near + Swag.vecSelect(ahead >= span / 2, ahead - span, ahead)
    }

    // Returns the slot of a key, or `FarNone`.
    mtd const find(key: u32)->u32
    {
        let words       = .words()
        let start       = mixBits(key)
        var result      = FarNone
        var isSearching = true
        var i           = 0_u32
        while isSearching and i < FarTries
        {
            let slot = (start + #wrap i) & (.slots - 1)
            let held = words[.entry(slot)]
            i += 1
            result      = held == key ? slot : FarNone
            isSearching = held != key and held != 0
        }

        return result
    }

    // Returns the slot of a key whose probe has its light, or `FarNone`.
    mtd const findLit(key: u32)->u32
    {
        let slot = .find(key)
        if slot == FarNone
        {
            return FarNone
        }

        return .words()[.entry(slot) + 2] != 0 ? slot : FarNone
    }

    // Uses a probe in this frame, and makes it when there is none.
    mtd const use(key: u32)
    {
        let words       = .words()
        let start       = mixBits(key)
        var free        = FarNone
        var owner       = 0_u32
        var isSearching = true
        var isFound     = false
        var i           = 0_u32
        while isSearching and i < FarTries
        {
            let at   = .entry((start + #wrap i) & (.slots - 1))
            let held = words[at]
            i += 1
            if held == key
            {
                words[at + 1] = .frame
                isFound       = true
            }
            else if free == FarNone and (held == 0 or .frame - #wrap words[at + 1] > FarKept)
            {
                free  = at
                owner = held
            }

            isSearching = held != key and held != 0
        }

        if not isFound and free != FarNone
        {
            let found = Swag.Shader.atomicCompareExchange(ref words[free], owner, key)
            if found == owner
            {
                words[free + 2] = 0
            }

            if found == owner or found == key
            {
                words[free + 1] = .frame
            }
        }
    }

    // Uses the eight probes around a point.
    mtd const useAround(position, eye: F32x3, dither: f32)
    {
        let level = FarProbes.levelOf(position, eye, dither)
        if level >= FarLevels
        {
            return
        }

        let base = cast(S32x3, Swag.floor(position / FarProbes.cellSize(level) - 0.5))
        for i in 8_s32
        {
            .use(FarProbes.keyOf(base + cast(S32x3, [i & 1, (i >> 1) & 1, i >> 2]), level))
        }
    }

    // Returns a tile of the list.
    mtd const tile(index: u32, eye: F32x3)->FarTile
    {
        let words  = .words()
        var result = FarTile{slot: FarNone}
        if index < Swag.min(words[.counter(FarTileCount, .frame)], .listSize())
        {
            let word   = words[.listAt(index)]
            let slot   = word & ((1_u32 << FarPlaceBits) - 1)
            let key    = words[.entry(slot)]
            let size   = FarProbes.cellSize((key - 1) >> 29)
            result.slot     = slot
            result.index    = (word >> FarPlaceBits) & FarTileMask
            result.step     = (word & FarCoarse) != 0 ? .texels / 8 : 1_u32
            result.isFirst  = (word & FarFirst) != 0
            result.position = (cast(F32x3, FarProbes.cellOf(key, eye)) + 0.5) * size
            result.start    = FarProbes.startOf(size)

            // Rays that always took the middle of their texels would miss the same small lights forever.
            result.inside = gatherCyclePlace(words[.entry(slot) + 3] & 0xFFFF) + 0.5 / cast(f32, GatherCycle)
        }

        return result
    }

    // Returns the share of the new rays of a tile in what its probe keeps.
    mtd const share(tile: *const FarTile)->f32
    {
        return tile.isFirst ? 1.0_f32 : 1 / cast(f32, clamp(.words()[.entry(tile.slot) + 3] & 0xFFFF, 1, FarAverage))
    }

    // Returns the first texel of the map that a lane of a tile holds.
    mtd const laneTexel(tile: *const FarTile, lane: u32)->U32x2
    {
        let across      = .texels / 8
        let inside: U32x2 = [lane & 7, lane >> 3]
        let corner: U32x2 = [tile.index % across, tile.index / across]
        return tile.step == 1 ? corner * 8 + inside : inside * tile.step
    }

    // Returns probe `corner` of the eight around a point, or `FarNone` when it holds no light.
    mtd const around(position, eye: F32x3, dither: f32, corner: s32)->u32
    {
        let level = FarProbes.levelOf(position, eye, dither)
        if level >= FarLevels
        {
            return FarNone
        }

        let base = cast(S32x3, Swag.floor(position / FarProbes.cellSize(level) - 0.5))
        return .findLit(FarProbes.keyOf(base + cast(S32x3, [corner & 1, (corner >> 1) & 1, corner >> 2]), level))
    }

    // Returns the light that comes to a point from past the cells around it, along a direction: the mix of the eight probes around the
    // point. Its reach is zero when none of them sees that way. `slots` are those that [[around]] gives.
    mtd const lightFrom(slots: [8] u32, position, normal, direction, eye: F32x3, dither: f32)->FarLight
    {
        var result: FarLight
        let level  = FarProbes.levelOf(position, eye, dither)
        let size   = FarProbes.cellSize(level)
        let start  = FarProbes.startOf(size)
        let place  = position / size - 0.5
        let base   = cast(S32x3, Swag.floor(place))
        let inside = place - Swag.floor(place)
        let maps   = .maps()
        let radius = FarRadius * start
        var total  = 0.0_f32
        for i in 8_s32
        {
            let corner: S32x3 = [i & 1, (i >> 1) & 1, i >> 2]
            let share  = Swag.vecSelect(corner == 1, inside, 1 - inside)
            let offset = position - (cast(F32x3, base + corner) + 0.5) * size

            // A probe behind the surface is on the other side of a wall. Its light comes in over a part of a cell, without an edge.
            let ahead  = clamp(-Swag.vecDot(offset, normal) / (FarFront * size), 0.0_f32, 1.0_f32)
            let weight = share.x * share.y * share.z * ahead
            let slot   = slots[i]
            if slot == FarNone or weight <= 0
            {
                continue
            }

            // Two places see the same distant point along two directions: aim at where the ray leaves a sphere around the probe.
            let along  = Swag.vecDot(offset, direction)
            let travel = Swag.sqrt(Swag.max(along * along - Swag.vecDot(offset, offset) + radius * radius, 0)) - along
            let aim    = (offset + direction * travel) / radius
            let texel  = .texelOf(aim)
            let far    = cast #bit (f32, maps[.texelAt(2, slot, texel)])

            // The ray of the point is free up to the sphere. A probe whose own rays stop before it, or meet the back of a surface, is
            // behind a wall. It fades out: one of its rays in a turn can graze the edge of the wall.
            let seen = weight * clamp(4 * far / radius - 3, 0.0_f32, 1.0_f32)
            if seen <= 0
            {
                continue
            }

            let scale = travel * travel / (radius * radius * Swag.max(Swag.vecDot(aim, direction), 0.1))
            result.light    += unpackLight(maps[.texelAt(1, slot, texel)]) * (scale * seen)
            result.distance += far * seen
            total           += seen
        }

        if total > FarLeastShare
        {
            result.light    = result.light / total
            result.distance = result.distance / total
            result.reach    = 2 * start
        }

        return result
    }
}
