#global #[Swag.StrictSafety]
#global namespace SoftGpu.Spirv

using Swag, Core

// A decoration of an id or of a member of a struct.
struct Deco
{
    member: u32     // Position of the member, or `WholeId`.
    kind:   SpvDeco
    value:  u32     // First operand of the decoration, zero without one.
    next:   u32     // Next decoration of the same id, or `NoValue`.
}

// Returns a decoration of `id`, or of a member of the struct `id`, or null.
func findDecoration(heads: [..] const u32, decorations: [..] const Deco, id: u32, kind: SpvDeco, member: u32 = WholeId)->maybe *const Deco
    where result from decorations
{
    var index = heads[id]
    while index != NoValue
    {
        let deco = ref decorations[index]
        if deco.member == member and deco.kind == kind
        {
            return deco
        }

        index = deco.next
    }

    return null
}

impl Decoder
{
    // Returns a decoration of `id`, or of a member of the struct `id`, or null.
    mtd findDeco(id: u32, kind: SpvDeco, member: u32 = WholeId)->maybe *const Deco
        where result from .decos
    {
        return findDecoration(.decoHead.toSlice(), .decos.toSlice(), id, kind, member)
    }

    // Returns whether `id`, or a member of the struct `id`, has the decoration `kind`.
    mtd hasDeco(id: u32, kind: SpvDeco, member: u32 = WholeId)->bool => .findDeco(id, kind, member) != null

    // Returns the first operand of a decoration of `id`, or of a member of the struct `id`, `fallback` without it.
    mtd decoValue(id: u32, kind: SpvDeco, fallback: u32 = 0, member: u32 = WholeId)->u32
    {
        let deco = .findDeco(id, kind, member)
        return deco ? deco.value : fallback
    }
}
