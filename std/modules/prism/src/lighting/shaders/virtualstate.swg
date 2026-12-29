#global #[Swag.StrictSafety]
#global internal
#global namespace Shading

// What the passes of the virtual shadow maps share: the state that the GPU keeps across the frames ([[Prism.VirtualShadowMaps]]).

const VirtualLights       = 2_u32
const VirtualLevels       = 16_u32
const VirtualPagesAcross  = 128_u32     // Pages across the window of a level.
const VirtualPageTexels   = 128_u32     // Texels across the tile of a page in the pool.
const VirtualPageBorder   = 8_u32       // Texels of border on each side of a page.
const VirtualPageInterior = VirtualPageTexels - 2 * VirtualPageBorder
const VirtualLevelPages   = VirtualPagesAcross * VirtualPagesAcross
const VirtualLightMarks   = VirtualLevels * VirtualLevelPages / 32     // Words of the marks of a light, one bit for each page of each level.
const VirtualPool         = 4096_u32     // Most physical pages: 64 by 64 tiles of the largest pool.
const VirtualSlots        = 256_u32

// A group is a level of a light.
const VirtualGroups = VirtualLights * VirtualLevels

// Marks of an entry, above the physical page plus one.
const PageDrawn     = 0x10000_u32     // The pool holds the depths of the page.
const PageStatic    = 0x20000_u32     // The static pool holds the depths of its still casters.
const PageRedraw    = 0x40000_u32     // A change made its drawn depths stale. It serves the frames, a little late, until a slot draws it again.
const PageIndexMask = 0xFFFF_u32

// Marks of the group of a slot.
const MovingSlot  = 0x100_u32     // It draws the moving casters alone, over the static depths of its page.
const RedrawnSlot = 0x200_u32     // It refreshes a page that still had depths.

struct VirtualState
{
    entries:  [VirtualLights] [VirtualLevels] [VirtualLevelPages] u32     // Of the pages of the window of a level, by their place modulo its size: zero, or the physical page plus one with its marks.
    pages:    [VirtualPool] VirtualPage
    counters: VirtualCounters
    misses:   [VirtualGroups] [VirtualPool] u32     // Pages asked for without a physical page, by their place in the level.
    requests: [VirtualGroups] [VirtualPool] u32     // Physical pages asked for and to draw.
    victims:  [VirtualPool] u32     // Physical pages that a miss can take: the free ones, then those asked for the longest ago.
    slots:    [VirtualSlots] VirtualSlot
}

// A physical page.
struct VirtualPage
{
    owner:  u32         // Its light by 16, its level, plus one, or zero when it is free.
    place:  [2] s32     // Across and down.
    serial: u32         // The last frame that asked for it.
}

// What a page slot draws.
struct VirtualSlot
{
    page:  u32         // The physical page plus one, or zero for none.
    group: u32         // With its marks.
    place: [2] s32     // Across and down.
}

// The counters of a frame, in the order of [[Prism.VirtualCounter]].
struct VirtualCounters
{
    requested:    u32
    cached:       u32
    drawn:        u32
    invalidated:  u32
    evicted:      u32
    resident:     u32
    available:    u32
    unplaced:     u32
    outside:      u32     // Groups that asked for a page out of the rectangle of its casters.
    viewDraws:    u32
    casterDraws:  u32
    drawingSlots: u32
    poolUsed:     u32
    short:        u32
    stale:        u32
    redrawn:      u32
    groups:       [VirtualGroups] VirtualGroupCounters
}

struct VirtualGroupCounters
{
    misses:        u32
    requests:      u32
    filled:        u32     // Full slots that it filled.
    waiting:       u32     // Pages that wait for a full slot,
    moving:        u32     // moving slots that it filled
    movingWaiting: u32     // and pages that wait for one.
    held:          u32     // Pages asked for whose still casters the static pool held.
    unused:        u32
}

impl VirtualState
{
    // Returns the entry of a page of a level of a light.
    mtd entryOf(light, level: u32, place: S32x2)->*u32
    {
        let across = cast #bit (u32, place.x) & (VirtualPagesAcross - 1)
        let down   = cast #bit (u32, place.y) & (VirtualPagesAcross - 1)
        return ref .entries[light][level][down * VirtualPagesAcross + across]
    }
}

func placeOf(words: [2] s32)->S32x2 => [words[0], words[1]]
