#global internal
#global namespace Shading

// Gives the pages of the virtual shadow maps their room on the GPU, in the frame whose depth marks them ([[Prism.VirtualShadowMaps]]).
//
// A frame runs these entries in this order: `clearPages`, `updatePages`, `requestPages`, `allocatePages`, `fillSlots`, `cullSlots` then
// `writePageTables`. They work on the state that lives across the frames ([[VirtualState]]).
struct VirtualPagesPush
{
    state:     u32     // Descriptors of the state,
    frame:     u32     // of the input of the frame ([[VirtualFrame]]),
    marks:     u32     // of the marks of its depth
    output:    u32     // and of the records of the slots, or of the light data.
    firstWord: u32     // Words of the state to clear.
    wordCount: u32
    lateMarks: u32     // Descriptor of the marks that the passes after the allocation of the frame before wrote.
    unused:    u32
}

// The input of a frame, which the CPU writes. The invalidated rectangles, then the templates of the records of the slots follow.
struct VirtualFrame
{
    serial:       u32
    pages:        u32     // Physical pages of the pool,
    columns:      u32     // and those across it.
    slots:        u32
    records:      u32     // Word of the templates of the records,
    rects:        u32     // and of the rectangles.
    templates:    u32     // Templates: one more for the second filter pool.
    hasLateMarks: u32
    keepsStatic:  u32     // Whether the pages keep the depths of their still casters apart.
    lights:       [VirtualLights] VirtualLightFrame
}

struct VirtualLightFrame
{
    levels:   u32
    events:   u32     // `ResetLight`, `StaleLight` and `RedrawLight`.
    exponent: s32     // Of the size of a texel of the first level.
    unused:   u32
    windows:  [VirtualLevels] [2] s32     // First page of the window of each level.
    groups:   [VirtualLevels] VirtualGroup
    toClip:   [VirtualLevels] [16] f32     // Transform of a page of each level centered on the axis of the light.
    earlier:  [VirtualLevels] [2] s32      // Windows of the frame before, which wrote the late marks.
    toWorld:  [VirtualLevels] [16] f32     // Inverse of `toClip`.
}

struct VirtualGroup
{
    first:       u32     // Its full slots.
    count:       u32
    casters:     PageRect     // Pages that its casters cover.
    firstRect:   u32          // Invalidated rectangles.
    rects:       u32
    firstMoving: u32     // Its moving slots.
    moving:      u32
    firstMoved:  u32     // Rectangles that the moving casters invalidated.
    moved:       u32
}

// Pages, the last ones included.
struct PageRect
{
    low, high: [2] s32
}

const ResetLight  = 1_u32     // Every page of the light is free.
const StaleLight  = 2_u32     // Every drawn page of the light is stale.
const RedrawLight = 4_u32     // Every drawn page of the light is to draw again, and serves the frames until it is.

// No slot, view, chunk or draw.
const NoDraw = 0xFFFFFFFF_u32

// Words of the record of a slot, which its draws read.
const SlotRecordWords = 256_u32

impl PageRect
{
    mtd const holds(place: S32x2)->bool => Swag.vecAll(place >= placeOf(.low)) and Swag.vecAll(place <= placeOf(.high))
}

private impl VirtualLightFrame
{
    // Returns the page of the window of a level whose entry is `local`.
    mtd const placeAt(level, local: u32)->S32x2
    {
        let window      = placeOf(.windows[level])
        let cell: S32x2 = [cast(s32, local % VirtualPagesAcross), cast(s32, local / VirtualPagesAcross)]
        return window + ((cell - window) & (cast(s32, VirtualPagesAcross) - 1))
    }
}

private impl VirtualPagesPush
{
    mtd const pages()->*VirtualState       => ref writableAt!{VirtualState}(.state)[0]
    mtd const input()->*const VirtualFrame => ref bufferAt!{VirtualFrame}(.frame)[0]

    // Tells whether one of some rectangles holds a page.
    mtd const holds(first, count: u32, place: S32x2)->bool
    {
        let words = bufferAt!{u32}(.frame)
        let rects = .input().rects
        for i in count
        {
            if recordAt!{PageRect}(words, rects + (first + i) * 4).holds(place)
            {
                return true
            }
        }

        return false
    }
}

// Tells whether a page counted from its window is in it.
private func isInWindow(local: S32x2)->bool
{
    return Swag.vecAll(cast(U32x2, local) < VirtualPagesAcross)
}

// Clears words of the state or of the marks.
#[Swag.Shader.Compute(64)]
func clearPages(push: VirtualPagesPush)
{
    let word = Swag.Shader.globalInvocationId().x
    if word < push.wordCount
    {
        writableAt!{u32}(push.state)[push.firstWord + word] = 0
    }
}

// Frees the pages of a light that dropped them, of a level that it no longer has, or out of their window, and drops the drawn pages of a
// light whose depths changed.
//
// A drawn page that an invalidated rectangle holds is to draw again, with its static depths, but it serves the frames until a slot
// draws it, so that its pixels never fall to a coarser level and back. When only the moving casters invalidated it, it keeps its static
// depths, and its next drawing starts from them.
#[Swag.Shader.Compute(64)]
func updatePages(push: VirtualPagesPush)
{
    let state    = push.pages()
    let input    = push.input()
    let physical = Swag.Shader.globalInvocationId().x
    if physical >= input.pages
    {
        return
    }

    let page  = ref state.pages[physical]
    let owner = page.owner
    if owner == 0
    {
        return
    }

    let index = (owner - 1) >> 4
    let level = (owner - 1) & 15
    let place = placeOf(page.place)
    let light = ref input.lights[index]
    let entry = state.entryOf(index, level, place)
    if light.events & ResetLight != 0 or
       level >= light.levels or
       not isInWindow(place - placeOf(light.windows[level]))
    {
        deref entry = 0
        page.owner  = 0
        return
    }

    let held = deref entry
    if held & (PageDrawn | PageStatic) == 0
    {
        return
    }

    if light.events & StaleLight != 0
    {
        deref entry = held & ~(PageDrawn | PageStatic | PageRedraw)
        if held & PageDrawn != 0
        {
            discard Swag.Shader.atomicAdd(ref state.counters.invalidated, 1)
        }

        return
    }

    let group     = ref light.groups[level]
    let isTouched = light.events & RedrawLight != 0 or push.holds(group.firstRect, group.rects, place)
    if not isTouched and not push.holds(group.firstMoved, group.moved, place)
    {
        return
    }

    var next = isTouched ? held & ~PageStatic : held
    if held & PageDrawn != 0
    {
        next |= PageRedraw
    }

    if next == held
    {
        return
    }

    deref entry = next
    if held & (PageDrawn | PageRedraw) == PageDrawn
    {
        discard Swag.Shader.atomicAdd(ref state.counters.invalidated, 1)
    }
}

// Takes the marks of the frame, and the late marks of the frame before, which it clears for the passes of this frame.
//
// A drawn page is cached. A page with room and not drawn, or to draw again, goes to the requests of its level, and any other one to its
// misses. Each page asked for is used by the frame, so no miss takes its room. A late mark asks for its page only where the window of
// the frame before held it, the light kept its pages, and the state did not start over.
#[Swag.Shader.Compute(64)]
func requestPages(push: VirtualPagesPush)
{
    let word = Swag.Shader.globalInvocationId().x
    if word >= VirtualLights * VirtualLightMarks
    {
        return
    }

    let state     = push.pages()
    let input     = push.input()
    let index     = word / VirtualLightMarks
    let first     = word % VirtualLightMarks * 32
    let level     = first / VirtualLevelPages
    let base      = first % VirtualLevelPages
    let light     = ref input.lights[index]
    let lates     = writableAt!{u32}(push.lateMarks)
    var bits      = bufferAt!{u32}(push.marks)[word]
    var postponed = lates[word]
    if postponed != 0
    {
        lates[word] = 0
        if input.hasLateMarks != 0 and light.events & ResetLight == 0 and level < light.levels
        {
            while postponed != 0
            {
                let bit = Swag.trailingZeros(postponed)
                postponed &= postponed - 1
                if isInWindow(light.placeAt(level, base + bit) - placeOf(light.earlier[level]))
                {
                    bits |= 1_u32 << bit
                }
            }
        }
    }

    if bits == 0 or level >= light.levels
    {
        return
    }

    let group    = index * VirtualLevels + level
    let casters  = light.groups[level].casters
    let counters = ref state.counters.groups[group]
    var cached, outside, stale, missing: u32
    discard Swag.Shader.atomicAdd(ref state.counters.requested, Swag.countOnes(bits))
    while bits != 0
    {
        let local = base + Swag.trailingZeros(bits)
        bits &= bits - 1
        let entry = state.entries[index][level][local]
        let place = light.placeAt(level, local)
        if entry == 0
        {
            if not casters.holds(place)
            {
                outside += 1
                continue
            }

            let at = Swag.Shader.atomicAdd(ref counters.misses, 1)
            if at < VirtualPool
            {
                state.misses[group][at] = local
            }

            continue
        }

        let physical = (entry & PageIndexMask) - 1
        state.pages[physical].serial = input.serial
        if entry & (PageDrawn | PageRedraw) == PageDrawn
        {
            cached += 1
            continue
        }

        // A stale depth that still serves counts, even when the list of the group is full.
        stale += entry & PageDrawn != 0 ? 1_u32 : 0
        let at = Swag.Shader.atomicAdd(ref counters.requests, 1)
        if at < VirtualPool
        {
            state.requests[group][at] = physical

            // Only a request without any depth reserves a full slot. A stale page still shadows what it covers until a slot is free.
            if entry & PageDrawn == 0 and casters.holds(place)
            {
                missing += 1
            }
        }
    }

    if outside != 0
    {
        discard Swag.Shader.atomicOr(ref state.counters.outside, 1_u32 << group)
        discard Swag.Shader.atomicAdd(ref counters.waiting, outside)
    }

    if cached != 0
    {
        discard Swag.Shader.atomicAdd(ref state.counters.cached, cached)
    }

    if stale != 0
    {
        discard Swag.Shader.atomicAdd(ref state.counters.stale, stale)
    }

    if missing != 0
    {
        discard Swag.Shader.atomicAdd(ref counters.filled, missing)
    }
}

private const AllocationGroup = 256_u32

// What an atomic addition takes to count one less.
private const MinusOne = 0xFFFFFFFF_u32

private groupshared var Sums:       [AllocationGroup] u32
private groupshared var FirstMiss:  [VirtualGroups + 1] u32     // First miss that each group places, in the order of the groups.
private groupshared var AgeBuckets: u32     // Buckets that hold a page.

// Returns a group by its place in the order of the allocation: the coarsest level first.
private func groupAt(order: u32)->u32 => (order & 1) * VirtualLevels + (VirtualLevels - 1 - order / 2)

// Returns the inclusive sum of a value over the invocations up to this one.
private func sumUpTo(value: u32)->u32
{
    let thread = Swag.Shader.localInvocationId().x
    Sums[thread] = value
    Swag.Shader.workgroupBarrier()
    var offset = 1_u32
    while offset < AllocationGroup
    {
        let add = thread >= offset ? Sums[thread - offset] : 0
        Swag.Shader.workgroupBarrier()
        Sums[thread] += add
        Swag.Shader.workgroupBarrier()
        offset <<= 1
    }

    return Sums[thread]
}

private impl VirtualState
{
    // Returns the bucket of the victims where a physical page is: zero when it is free, one for the pages asked for the longest ago through
    // 31 for those of the frame before, 32 for those of this frame.
    mtd const bucketOf(physical, serial: u32)->u32
    {
        let page = ref .pages[physical]
        if page.owner == 0
        {
            return 0
        }

        let age = serial - page.serial
        return age == 0 ? 32 : 31 - Swag.min(31 - Swag.leadingZeros(age), 30)
    }

    // Admits only the misses for which their level has slots and entries left by the pages in the pool without any depth.
    //
    // A miss without room must not take the room of depths that a later frame could still read.
    mtd admitMisses(input: *const VirtualFrame)
    {
        var total: u32
        for order in VirtualGroups
        {
            let group    = groupAt(order)
            let counters = ref .counters.groups[group]
            let full     = input.lights[group / VirtualLevels].groups[group % VirtualLevels].count
            let free     = full - Swag.min(full, counters.filled)
            let queued   = Swag.min(counters.requests, VirtualPool)
            let misses   = counters.misses
            let admitted = Swag.min(misses, Swag.min(free, VirtualPool - queued))
            FirstMiss[order] = total
            total += admitted
            counters.filled  = 0
            counters.moving  = 0
            counters.waiting += misses - admitted
        }

        FirstMiss[VirtualGroups] = total
    }

    // Lists the victims, bucket by bucket, those of a bucket in the order of the pages, until `misses` of them, and returns their number.
    mtd listVictims(pages, serial, misses: u32)->u32
    {
        let thread = Swag.Shader.localInvocationId().x
        let share  = (pages + AllocationGroup - 1) / AllocationGroup
        let begin  = Swag.min(thread * share, pages)
        let end    = Swag.min(begin + share, pages)
        if thread == 0
        {
            AgeBuckets = 0
        }

        Swag.Shader.workgroupBarrier()

        // The buckets of the pages of this invocation, which it reads once.
        var mine: u32
        if misses != 0
        {
            for physical in begin until end
            {
                let bucket = .bucketOf(physical, serial)
                mine |= bucket < 32 ? 1_u32 << bucket : 0
            }

            discard Swag.Shader.atomicOr(ref AgeBuckets, mine)
        }

        Swag.Shader.workgroupBarrier()
        var available: u32
        var left = AgeBuckets
        while left != 0 and available < misses
        {
            let bucket = Swag.trailingZeros(left)
            left &= left - 1

            var members, count: u32
            if mine & (1_u32 << bucket) != 0
            {
                for physical in begin until end
                {
                    if .bucketOf(physical, serial) == bucket
                    {
                        members |= 1_u32 << (physical - begin)
                        count   += 1
                    }
                }
            }

            var at = available + sumUpTo(count) - count
            while members != 0
            {
                .victims[at] = begin + Swag.trailingZeros(members)
                members      &= members - 1
                at           += 1
            }

            available += Sums[AllocationGroup - 1]
            Swag.Shader.workgroupBarrier()
        }

        return available
    }

    // Gives a victim to each miss that has one.
    mtd placeMisses(input: *const VirtualFrame, available, misses: u32)
    {
        var order = 0_u32
        var index = Swag.Shader.localInvocationId().x
        while index < misses
        {
            while FirstMiss[order + 1] <= index
            {
                order += 1
            }

            let group    = groupAt(order)
            let light    = group / VirtualLevels
            let level    = group % VirtualLevels
            let counters = ref .counters.groups[group]
            if index >= available
            {
                discard Swag.Shader.atomicAdd(ref .counters.unplaced, 1)
                discard Swag.Shader.atomicAdd(ref counters.waiting, 1)
                index += AllocationGroup
                continue
            }

            let place    = input.lights[light].placeAt(level, .misses[group][index - FirstMiss[order]])
            let physical = .victims[index]
            let page     = ref .pages[physical]
            let owner    = page.owner
            if owner != 0
            {
                let entry = .entryOf((owner - 1) >> 4, (owner - 1) & 15, placeOf(page.place))
                if deref entry & PageDrawn != 0
                {
                    discard Swag.Shader.atomicAdd(ref .counters.evicted, 1)
                }

                deref entry = 0
            }

            deref page = {1 + light * VirtualLevels + level, [place.x, place.y], input.serial}
            deref .entryOf(light, level, place) = physical + 1
            discard Swag.Shader.atomicAdd(ref counters.misses, MinusOne)
            let request = Swag.Shader.atomicAdd(ref counters.requests, 1)
            if request < VirtualPool
            {
                .requests[group][request] = physical
            }

            index += AllocationGroup
        }
    }

    // Gives a slot of its group to a page asked for, a moving one when the static pool holds its still casters and the group has one left.
    mtd fillSlot(input: *const VirtualFrame, group, physical: u32, redraws: bool)
    {
        let light    = group / VirtualLevels
        let level    = group % VirtualLevels
        let range    = ref input.lights[light].groups[level]
        let counters = ref .counters.groups[group]
        let place    = placeOf(.pages[physical].place)
        let entry    = .entryOf(light, level, place)
        let held     = deref entry
        if (held & PageRedraw != 0) != redraws
        {
            return
        }

        if not range.casters.holds(place)
        {
            discard Swag.Shader.atomicOr(ref .counters.outside, 1_u32 << group)
            discard Swag.Shader.atomicAdd(ref counters.waiting, 1)
            return
        }

        let isLayered = input.keepsStatic != 0
        let isKept    = isLayered and held & PageStatic != 0
        var slot      = NoDraw
        var kind      = 0_u32
        if isKept
        {
            discard Swag.Shader.atomicAdd(ref counters.held, 1)
            let moving = Swag.Shader.atomicAdd(ref counters.moving, 1)
            if moving < range.moving
            {
                slot = range.firstMoving + moving
                kind = MovingSlot
            }
        }

        if slot == NoDraw
        {
            let rank = Swag.Shader.atomicAdd(ref counters.filled, 1)
            if rank < range.count
            {
                slot = range.first + rank
            }
        }

        if slot == NoDraw
        {
            if isKept
            {
                discard Swag.Shader.atomicAdd(ref counters.movingWaiting, 1)
            }
            else
            {
                discard Swag.Shader.atomicAdd(ref counters.waiting, 1)
            }

            return
        }

        .slots[slot] = {physical + 1, group | kind | (redraws ? RedrawnSlot : 0), [place.x, place.y]}
        if held & PageDrawn != 0
        {
            discard Swag.Shader.atomicAdd(ref .counters.stale, MinusOne)
        }

        var next = (held | PageDrawn) & ~PageRedraw
        if kind == 0
        {
            next = isLayered ? next | PageStatic : next & ~PageStatic
        }

        deref entry = next
        discard Swag.Shader.atomicAdd(ref .counters.drawn, 1)
        if redraws
        {
            discard Swag.Shader.atomicAdd(ref .counters.redrawn, 1)
        }
    }
}

// Gives a physical page to each miss that the frame can draw, the coarsest level first, then the slots of each level to its requests.
//
// The misses take the free pages, then those asked for the longest ago and not by this frame, so a full pool never drops a page that the
// frame reads. A request past the slots of its level, or out of the rectangle of its casters, waits for a later frame. While the pages
// keep their still casters apart, a page whose static depths are in the static pool takes a moving slot of its level, or else a full
// one, and a page drawn in a full slot gets its static depths.
#[Swag.Shader.Compute(256)]
func allocatePages(push: VirtualPagesPush)
{
    let state  = push.pages()
    let input  = push.input()
    let thread = Swag.Shader.localInvocationId().x
    state.slots[thread] = {}
    if thread == 0
    {
        state.admitMisses(input)
    }

    Swag.Shader.memoryBarrier(.Buffer | .Workgroup)
    Swag.Shader.workgroupBarrier()

    // A frame that can draw no new page lists no victim.
    let misses    = FirstMiss[VirtualGroups]
    let available = state.listVictims(input.pages, input.serial, misses)
    if thread == 0
    {
        state.counters.available = available
    }

    Swag.Shader.memoryBarrier(.Buffer | .Workgroup)
    Swag.Shader.workgroupBarrier()
    state.placeMisses(input, available, misses)
    Swag.Shader.memoryBarrier(.Buffer | .Workgroup)
    Swag.Shader.workgroupBarrier()

    // The holes come before the stale depths. Both phases give each request to the same invocation. A page that the first one draws is no
    // longer to draw again, so it cannot take two slots.
    for phase in 2_u32
    {
        for group in VirtualGroups
        {
            let requests = Swag.min(state.counters.groups[group].requests, VirtualPool)
            var index    = thread
            while index < requests
            {
                state.fillSlot(input, group, state.requests[group][index], phase == 1)
                index += AllocationGroup
            }
        }

        Swag.Shader.memoryBarrier(.Buffer | .Workgroup)
        Swag.Shader.workgroupBarrier()
    }

    var resident: u32
    var physical = thread
    while physical < input.pages
    {
        let page  = ref state.pages[physical]
        let owner = page.owner
        if owner != 0 and deref state.entryOf((owner - 1) >> 4, (owner - 1) & 15, placeOf(page.place)) & PageDrawn != 0
        {
            resident += 1
        }

        physical += AllocationGroup
    }

    if resident != 0
    {
        discard Swag.Shader.atomicAdd(ref state.counters.resident, resident)
    }
}

// Writes the record of each page slot: the template of the frame, with the transform from the world to the clip space of its page and the
// inverse of this transform, or with one that leaves every caster out.
//
// With two templates, it also writes the record of the slot for the second filter pool, `VirtualSlots` records further.
#[Swag.Shader.Compute(64)]
func fillSlots(push: VirtualPagesPush)
{
    let input     = push.input()
    let words     = bufferAt!{u32}(push.frame)
    let records   = writableAt!{u32}(push.output)
    let slot      = Swag.Shader.workgroupId().x
    let thread    = Swag.Shader.localInvocationId().x
    let templates = Swag.max(input.templates, 1)
    for i in templates
    {
        let target = (i * VirtualSlots + slot) * SlotRecordWords
        let source = input.records + i * SlotRecordWords
        var word   = 32 + thread
        while word < SlotRecordWords
        {
            records[target + word] = words[source + word]
            word += 64
        }
    }

    if thread >= 32
    {
        return
    }

    let value = cast #bit (u32, slotTransform(input, bufferAt!{VirtualState}(push.state)[0].slots[slot], thread))
    for i in templates
    {
        records[(i * VirtualSlots + slot) * SlotRecordWords + thread] = value
    }
}

// Returns a float of the transform of a slot, then of its inverse.
private func slotTransform(input: *const VirtualFrame, slot: VirtualSlot, word: u32)->f32
{
    let element = word & 15
    if slot.page == 0
    {
        // The clip X is four times W, so that no caster reaches the tile. Z grows along the Z of the world, the way a caster moves away from
        // the light.
        let isOne = element == 0 or element == 5 or element == 10 or element == 15
        return isOne ? 1 : word == 12 ? 4 : 0
    }

    let group  = slot.group & ~(MovingSlot | RedrawnSlot)
    let light  = ref input.lights[group / VirtualLevels]
    let level  = group % VirtualLevels
    let texel  = powerOfTwo(light.exponent + cast #bit (s32, level))
    let half   = texel * cast(f32, VirtualPageTexels) * 0.5
    let place  = cast(F32x2, placeOf(slot.place))
    let center = (place + 0.5) * (texel * cast(f32, VirtualPageInterior))
    if word < 16
    {
        // The centered page moves along the clip X and Y to its place.
        let value = light.toClip[level][element]
        return element == 12 ? value - center.x / half : element == 13 ? value - center.y / half : value
    }

    // The inverse first moves them back.
    let value = light.toWorld[level][element]
    if element < 12
    {
        return value
    }

    return value + (center.x / half * light.toWorld[level][element - 12] + center.y / half * light.toWorld[level][element - 8])
}

// What the culling of the slots reads and writes.
struct VirtualCullPush
{
    state:   u32     // Descriptors of the state,
    table:   u32     // of the table of the frame ([[SlotTable]]),
    records: u32     // of the records of the slots,
    draws:   u32     // of the indirect draws that it writes,
    culled:  u32     // of the instances of the shadow views that the culling kept,
    boxes:   u32     // of the boxes of the instances, zero for none,
    cut:     u32     // and of the cut buffer.
    unused:  u32
}

// The table that the CPU writes. The place of the list of each bucket, the [[SlotCasters]] of each slot, the [[CasterTemplate]], the
// [[CutRun]] and the [[BinJob]] follow.
struct SlotTable
{
    slots:     u32
    buckets:   u32     // Buckets of instances culled on the GPU.
    pool:      u32     // Word of the draws where the pool of instances starts,
    poolSize:  u32     // and instances that it holds.
    templates: u32     // Words of the table of the templates,
    runs:      u32     // of the runs
    jobs:      u32     // and of the jobs.
    models:    u32     // Descriptor of the draw records.
    unused:    [8] u32
}

// The casters of a slot, and where its draws are.
struct SlotCasters
{
    keys:         u32     // Its first template,
    keyCount:     u32
    filters:      u32     // the first one of its casters that filter light,
    filterCount:  u32
    arguments:    u32     // the arguments of the buckets of its view in the culled buffer, `NoDraw` for none,
    lists:        u32     // and the first list of their instances.
    runs:         u32     // Its first run of clusters,
    runCount:     u32
    output:       u32     // the word of its draws,
    moving:       u32     // its first template of a moving caster,
    movingCount:  u32
    movingOutput: u32
    firstSlot:    u32     // the full slots of its level
    slotCount:    u32
    bins:         u32     // and the word of its compact lists.
}

struct IndexedDraw
{
    indices:   u32
    instances: u32
    first:     u32
    vertex:    u32
    instance:  u32
}

// A caster that the CPU chose: its draw, then the box of its instance in the world.
struct CasterTemplate
{
    draw:   IndexedDraw
    unused: u32
    center: [3] f32
    extent: [3] f32     // Negative for no box.
}

// The draws of a bucket of the cut, whose clusters each slot of a level draws.
struct CutRun
{
    count:     u32     // Word of their number, in the cut buffer.
    capacity:  u32
    list:      u32     // Word of their instances.
    isBinned:  u32     // Whether a job lists them for each slot.
    arguments: u32     // Word of the only draw of the bucket, `NoDraw` for a counted one.
}

// The draws of a bucket of the cut to list for each slot that they reach.
struct BinJob
{
    firstSlot: u32
    slotCount: u32
    count:     u32
    capacity:  u32
    instances: u32
    arguments: u32
    chunk:     u32     // Descriptor of the chunk of the pages of the clusters, `NoDraw` for the draws of instances.
    offset:    u32     // Of the lists of the bucket in those of a slot.
}

private const CullGroup = 64_u32

private groupshared var IsShort: u32     // Whether the pool could not hold the instances of the slot.
private groupshared var Kept:    [VirtualSlots] u32       // Of each slot of a job, the draws that reach it,
private groupshared var Shifts:  [VirtualSlots] F32x2     // the move of its page in clip space,
private groupshared var Bins:    [VirtualSlots] u32       // its list,
private groupshared var Pages:   [VirtualSlots] u32       // and its page.

// The clip X and Y of a page.
private struct PageAxes
{
    x, y: F32x4
}

private impl PageAxes
{
    // Returns the middle of a box, and how far it reaches.
    mtd const project(center, extent: F32x3)->struct {middle, reach: F32x2}
    {
        let middle: F32x2 = [Swag.vecDot(.x.xyz, center), Swag.vecDot(.y.xyz, center)]
        let reach:  F32x2 = [Swag.vecDot(Swag.abs(.x.xyz), extent), Swag.vecDot(Swag.abs(.y.xyz), extent)]
        return {middle, reach}
    }

    mtd const move()->F32x2 => [.x.w, .y.w]

    // Tells whether a box of the world reaches the tile of the page, with its border.
    mtd const reaches(center, extent: F32x3)->bool
    {
        if extent.x < 0
        {
            return false
        }

        let box = .project(center, extent)
        return Swag.vecAll(Swag.abs(box.middle + .move()) - box.reach <= 1)
    }
}

private impl VirtualCullPush
{
    mtd const pages()->*VirtualState     => ref writableAt!{VirtualState}(.state)[0]
    mtd const header()->*const SlotTable => ref bufferAt!{SlotTable}(.table)[0]

    mtd const castersOf(slot: u32)->*const SlotCasters
    {
        let first = cast(u32, #sizeof(SlotTable) / 4) + .header().buckets
        return recordAt!{SlotCasters}(bufferAt!{u32}(.table), first + slot * cast(u32, #sizeof(SlotCasters) / 4))
    }

    mtd const axesOf(slot: u32)->PageAxes
    {
        let m     = bufferAt!{f32}(.records)
        let first = slot * SlotRecordWords
        return {[m[first], m[first + 4], m[first + 8], m[first + 12]], [m[first + 1], m[first + 5], m[first + 9], m[first + 13]]}
    }

    mtd const hasPage(slot: u32)->bool => bufferAt!{VirtualState}(.state)[0].slots[slot].page != 0

    mtd const isBoxIn(axes: *const PageAxes, instance: u32)->bool
    {
        let record = cullRecordAt(.boxes, instance)
        return axes.reaches(record.center.xyz, record.extent.xyz)
    }

    mtd const countCasters(count: u32)
    {
        if count != 0
        {
            discard Swag.Shader.atomicAdd(ref .pages().counters.casterDraws, count)
        }
    }

    mtd const countViews(count: u32)
    {
        if count != 0
        {
            discard Swag.Shader.atomicAdd(ref .pages().counters.viewDraws, count)
        }
    }

    // Writes the draws of some templates, without an instance for those that do not reach the page.
    mtd const cullTemplates(first, count, target: u32, axes: *const PageAxes, isFilled: bool)
    {
        let words = bufferAt!{u32}(.table)
        let base  = .header().templates
        var index = Swag.Shader.localInvocationId().x
        var kept: u32
        if index == 0
        {
            .countViews(count)
        }

        while index < count
        {
            let template      = recordAt!{CasterTemplate}(words, base + (first + index) * cast(u32, #sizeof(CasterTemplate) / 4))
            var draw          = template.draw
            let center: F32x3 = [template.center[0], template.center[1], template.center[2]]
            let extent: F32x3 = [template.extent[0], template.extent[1], template.extent[2]]
            if isFilled and axes.reaches(center, extent)
            {
                kept += 1
            }
            else
            {
                draw.instances = 0
            }

            deref recordTo!{IndexedDraw}(writableAt!{u32}(.draws), target + index * 5) = draw
            index += CullGroup
        }

        .countCasters(kept)
    }

    // Lists the instances of each bucket of the view that reach the page, in the pool.
    //
    // The buckets are independent, and most hold a few instances: the first 32 tests stay in a register, so their boxes are read once.
    mtd const cullBuckets(casters: *const SlotCasters, axes: *const PageAxes, isFilled: bool)
    {
        let table   = .header()
        let words   = bufferAt!{u32}(.table)
        let culled  = bufferAt!{u32}(.culled)
        let draws   = writableAt!{u32}(.draws)
        let written = casters.output + (casters.keyCount + casters.filterCount) * 5
        var bucket  = Swag.Shader.localInvocationId().x
        while bucket < table.buckets
        {
            let target = recordTo!{IndexedDraw}(draws, written + bucket * 5)
            let source = casters.arguments + bucket * 5
            let count  = casters.arguments == NoDraw ? 0 : culled[source + 1]
            let list   = casters.lists + words[cast(u32, #sizeof(SlotTable) / 4) + bucket]
            bucket += CullGroup
            .countViews(count)
            if not isFilled or count == 0
            {
                // An empty slot still replaces what the frame before drew.
                deref target = {}
                continue
            }

            var mask, kept: u32
            for index in count
            {
                if .isBoxIn(axes, culled[list + index])
                {
                    mask |= index < 32 ? 1_u32 << index : 0
                    kept += 1
                }
            }

            let first = kept != 0 ? Swag.Shader.atomicAdd(ref .pages().counters.poolUsed, kept) : 0
            if first > table.poolSize or kept > table.poolSize - first
            {
                discard Swag.Shader.atomicOr(ref IsShort, 1)
                kept = 0
            }

            var place = table.pool + first
            var draw  = deref recordAt!{IndexedDraw}(culled, source)
            draw.instances = kept
            draw.instance  = place
            deref target   = draw
            if kept == 0
            {
                continue
            }

            .countCasters(kept)
            while mask != 0
            {
                draws[place] = culled[list + Swag.trailingZeros(mask)]
                mask         &= mask - 1
                place        += 1
            }

            for index in 32_u32 until count
            {
                let instance = culled[list + index]
                if .isBoxIn(axes, instance)
                {
                    draws[place] = instance
                    place        += 1
                }
            }
        }
    }

    // Returns the first of some slots that has a page, or the one after them.
    mtd const firstFilled(first, count: u32)->u32
    {
        var slot = first
        while slot < first + count and not .hasPage(slot)
        {
            slot += 1
        }

        return slot
    }

    // Returns what holds the boxes of the instances of a run of clusters in the clip space of the slots, or whether nothing bounds it.
    mtd const boundRun(run: *const CutRun, count: u32, axes: *const PageAxes)->struct {low, high: F32x2, isBounded: bool}
    {
        let cut   = bufferAt!{u32}(.cut)
        var low   = splat2(3.4e38)
        var high  = splat2(-3.4e38)
        var last  = NoDraw
        for i in count
        {
            let instance = cut[run.list + i]
            if instance == last
            {
                continue
            }

            last = instance
            let record = cullRecordAt(.boxes, instance)
            let extent = record.extent.xyz
            if extent.x < 0
            {
                return {low, high, false}
            }

            let box   = axes.project(record.center.xyz, extent)
            let reach = box.reach + 1e-5 * (Swag.abs(box.middle) + box.reach + 1)
            low  = Swag.min(low, box.middle - reach)
            high = Swag.max(high, box.middle + reach)
        }

        return {low, high, true}
    }

    // Gives the runs of clusters of a level to its full slots. An invocation reads a run once and projects its bounds once: the pages of
    // a level only differ by a move.
    mtd const shareRuns(slot: u32, casters: *const SlotCasters)
    {
        if casters.runCount == 0
        {
            return
        }

        let table   = .header()
        let words   = bufferAt!{u32}(.table)
        let cut     = bufferAt!{u32}(.cut)
        let records = bufferAt!{f32}(.records)
        let draws   = writableAt!{u32}(.draws)
        let first   = casters.firstSlot
        let span    = casters.slotCount
        let filled  = .firstFilled(first, span)
        let hasPage = filled < first + span
        let axes    = .axesOf(hasPage ? filled : first)
        let output  = .castersOf(first).output
        let stride  = span > 1 ? .castersOf(first + 1).output - output : 0
        let before  = casters.keyCount + casters.filterCount + table.buckets
        var index   = Swag.Shader.localInvocationId().x + (slot - first) * CullGroup
        var seen, kept: u32
        while index < casters.runCount
        {
            let run    = recordAt!{CutRun}(words, table.runs + (casters.runs + index) * cast(u32, #sizeof(CutRun) / 4))
            let target = output + (before + index) * 5
            index += span * CullGroup
            if run.isBinned != 0
            {
                continue
            }

            let count     = Swag.min(cut[run.count], run.capacity)
            var low       = splat2(0)
            var high      = splat2(0)
            var isBounded = .boxes != 0 and count != 0 and count <= 128 and hasPage
            if isBounded
            {
                let bounds = .boundRun(run, count, ref axes)
                low       = bounds.low
                high      = bounds.high
                isBounded = bounds.isBounded
            }

            seen += count * span
            for page in span
            {
                let tile   = first + page
                var isKept = count != 0 and .hasPage(tile)
                if isKept and isBounded
                {
                    let at = tile * SlotRecordWords + 12
                    let shift: F32x2 = [records[at], records[at + 1]]
                    isKept = Swag.vecAll(low + shift <= 1) and Swag.vecAll(high + shift >= -1)
                }

                let place = target + page * stride
                if run.arguments != NoDraw
                {
                    // An only draw is a plain command: an empty page clears all of it, its first instance too.
                    var draw: IndexedDraw
                    if isKept
                    {
                        draw = deref recordAt!{IndexedDraw}(cut, run.arguments)
                    }

                    deref recordTo!{IndexedDraw}(draws, place) = draw
                }
                else
                {
                    draws[place] = isKept ? count : 0
                }

                kept += isKept ? count : 0
            }
        }

        .countViews(seen)
        .countCasters(kept)
    }

    // Returns the middle and the reach in clip space of a draw of a job, wider for the rounding.
    mtd const boundDraw(job: *const BinJob, draw: u32, axes: *const PageAxes)->struct {middle, reach: F32x2}
    {
        let cut      = bufferAt!{u32}(.cut)
        let instance = cut[job.instances + draw]
        if job.chunk == NoDraw
        {
            let record = cullRecordAt(.boxes, instance)
            let extent = record.extent.xyz
            let box    = axes.project(record.center.xyz, extent)
            let reach  = box.reach + 1
            return {box.middle, extent.x < 0 ? splat2(3.4e38) : reach + 1e-5 * (Swag.abs(box.middle) + reach + 1)}
        }

        // The box of the positions of the page of the cluster, moved by the transform of its instance.
        let page   = pageOf(job.chunk, cut[job.arguments + draw * 5 + 3]).box()
        let location = drawRecordLocation(.header().models, instance)
        let model    = bufferAt!{F32x4}(location.x)
        let center = 0.5 * (page.low + page.high)
        let extent = 0.5 * (page.high - page.low)
        let far    = Swag.max(Swag.abs(page.low), Swag.abs(page.high))
        var middle = splat2(0)
        var reach  = splat2(1)
        var scale  = splat2(0)
        for column in 4_u32
        {
            let v      = model[location.y * DrawRecordVectors + column].xyz
            let part   = axes.project(v, Swag.abs(v))
            let isMove = column == 3
            middle += part.middle * (isMove ? 1.0_f32 : center[column])
            reach  += Swag.abs(part.middle) * (isMove ? 0.0_f32 : extent[column])
            scale  += part.reach * (isMove ? 1.0_f32 : far[column])
        }

        return {middle, reach + 1e-5 * (scale + Swag.abs(middle) + 1)}
    }

    // Lists the draws of a job for each slot of its level that they reach.
    //
    // It projects each cluster or instance once, then appends its index, or its indexed draw, to the lists of the tiles that it reaches.
    // Each list holds the whole run.
    mtd const listDraws(index: u32)
    {
        let words  = bufferAt!{u32}(.table)
        let cut    = bufferAt!{u32}(.cut)
        let draws  = writableAt!{u32}(.draws)
        let state  = .pages()
        let thread = Swag.Shader.localInvocationId().x
        let job    = deref recordAt!{BinJob}(words, .header().jobs + index * cast(u32, #sizeof(BinJob) / 4))
        let count  = Swag.min(cut[job.count], job.capacity)
        var i      = thread
        while i < job.slotCount
        {
            let slot = job.firstSlot + i
            Kept[i]   = 0
            Pages[i]  = state.slots[slot].page
            Shifts[i] = .axesOf(slot).move()
            Bins[i]   = .castersOf(slot).bins + job.offset
            i         += CullGroup
        }

        Swag.Shader.workgroupBarrier()
        var filled: u32
        while filled < job.slotCount and Pages[filled] == 0
        {
            filled += 1
        }

        if filled < job.slotCount
        {
            let axes = .axesOf(job.firstSlot + filled)
            var draw = thread
            while draw < count
            {
                let bounds = .boundDraw(ref job, draw, ref axes)
                for slot in job.slotCount
                {
                    if Pages[slot] == 0 or not Swag.vecAll(Swag.abs(bounds.middle + Shifts[slot]) <= bounds.reach)
                    {
                        continue
                    }

                    // The vertex stage still finds the instance and the offset of the caster by the first instance of the draw.
                    let rank = Swag.Shader.atomicAdd(ref Kept[slot], 1)
                    let list = Bins[slot] + 4
                    if job.chunk == NoDraw
                    {
                        if job.count == job.arguments + 1
                        {
                            let at = Bins[slot] + 5 + rank
                            draws[at] = cut[job.instances + draw]
                            draws[at + job.capacity] = cut[job.instances + draw + job.capacity]
                        }
                        else
                        {
                            deref recordTo!{IndexedDraw}(draws, list + rank * 5) = deref recordAt!{IndexedDraw}(cut, job.arguments + draw * 5)
                        }
                    }
                    else
                    {
                        draws[list + rank] = draw
                    }
                }

                draw += CullGroup
            }
        }

        Swag.Shader.workgroupBarrier()
        i = thread
        while i < job.slotCount
        {
            if job.chunk == NoDraw and job.count == job.arguments + 1
            {
                var command = deref recordAt!{IndexedDraw}(cut, job.arguments)
                command.instances = Kept[i]
                command.instance = 0
                deref recordTo!{IndexedDraw}(draws, Bins[i]) = command
            }
            else
            {
                // The dispatch of the mesh tasks, then the number of draws.
                deref recordTo!{#type [4] u32}(draws, Bins[i]) = [(Kept[i] + 31) / 32, 1, 1, Kept[i]]
            }
            .countCasters(Kept[i])
            i += CullGroup
        }

        if thread == 0
        {
            .countViews(count * job.slotCount)
        }
    }
}

// Keeps the casters of each page slot that reach its page, one workgroup a slot, in the indirect draws of the slot
// ([[Prism.Renderer.planVirtualSlotDraws]]), then lists the draws of the jobs, one workgroup a job.
//
// An empty slot draws nothing. The slots of a level share the casters of a view, and the moving casters of a slot are drawn over the
// static depths of its page. When the pool is too small for the instances of a slot, its page stays undrawn, so that a later frame draws
// it with a larger pool.
#[Swag.Shader.Compute(64)]
func cullSlots(push: VirtualCullPush)
{
    let slot  = Swag.Shader.workgroupId().x
    let table = push.header()
    if slot >= table.slots
    {
        push.listDraws(slot - table.slots)
        return
    }

    let state    = push.pages()
    let isFirst  = Swag.Shader.localInvocationId().x == 0
    let casters  = push.castersOf(slot)
    let isFilled = push.hasPage(slot)
    let axes     = push.axesOf(slot)
    push.cullTemplates(casters.keys, casters.keyCount, casters.output, ref axes, isFilled)
    push.cullTemplates(casters.filters, casters.filterCount, casters.output + casters.keyCount * 5, ref axes, isFilled)
    push.cullTemplates(casters.moving, casters.movingCount, casters.movingOutput, ref axes, isFilled)
    if isFirst
    {
        IsShort = 0
        if isFilled
        {
            discard Swag.Shader.atomicAdd(ref state.counters.drawingSlots, 1)
        }
    }

    Swag.Shader.workgroupBarrier()
    push.cullBuckets(casters, ref axes, isFilled)
    Swag.Shader.workgroupBarrier()
    push.shareRuns(slot, casters)
    if IsShort != 0 and isFirst
    {
        let drawn = state.slots[slot]
        let group = drawn.group & ~(MovingSlot | RedrawnSlot)
        let entry = state.entryOf(group / VirtualLevels, group % VirtualLevels, placeOf(drawn.place))
        deref entry = deref entry & ~(PageDrawn | PageStatic | PageRedraw)
        discard Swag.Shader.atomicAdd(ref state.counters.drawn, MinusOne)
        if drawn.group & RedrawnSlot != 0
        {
            discard Swag.Shader.atomicAdd(ref state.counters.redrawn, MinusOne)
        }

        discard Swag.Shader.atomicAdd(ref state.counters.short, 1)
    }
}

// Writes the tables of the pages of a frame in the light data.
//
// The table of a level has 16 bits for each page of its window: the physical page plus one when it is drawn, or zero. Each invocation
// writes a texel of eight entries.
#[Swag.Shader.Compute(64)]
func writePageTables(push: VirtualPagesPush)
{
    const Texels = VirtualLevelPages / 8
    let index  = Swag.Shader.globalInvocationId().x
    let texel  = index % Texels
    let level  = index / Texels % VirtualLevels
    let light  = index / (Texels * VirtualLevels)
    let lights = writableAt!{U32x4}(push.output)
    if light >= VirtualLights or light >= lights[2].w
    {
        return
    }

    let record = lights[4 + light].w
    if record == 0 or level >= lights[record + 4].y
    {
        return
    }

    let table = lights[record + VirtualRecordTexels + level].z
    if table == 0xFFFFFFFF
    {
        return
    }

    let state = ref bufferAt!{VirtualState}(push.state)[0]
    var words: [4] u32
    for i in 4_u32
    {
        let first = texel * 8 + i * 2
        words[i] = drawnPage(state.entries[light][level][first]) | (drawnPage(state.entries[light][level][first + 1]) << 16)
    }

    lights[record + table + texel] = [words[0], words[1], words[2], words[3]]
}

// Texels of the record of a light before the windows of its levels.
const VirtualRecordTexels = 9_u32

private func drawnPage(entry: u32)->u32 => entry & PageDrawn != 0 ? entry & PageIndexMask : 0
