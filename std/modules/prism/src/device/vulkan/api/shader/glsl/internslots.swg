#global internal
#global namespace Vulkan.Shader.Glsl

using Core

// The hash table of an interning table: it maps a hash to indices of entries kept elsewhere.
//
// A slot holds the hash above the index plus one, so a probe reads an entry only when the hashes
// match, and growth needs no entry at all.
struct InternSlots
{
    slots: Array!{u64}
    used:  u32
}

impl InternSlots
{
    mtd clear()
    {
        if .used
        {
            Memory.clear(.slots.storage(), .slots.count * #sizeof(u64))
            .used = 0
        }
    }

    // Adds the entry `index` under `hash`.
    mtd insert(hash, index: u32)
    {
        if .used * 2 >= .slots.count
        {
            .grow()
        }

        .place((cast(u64, hash) << 32) | (index + 1))
        .used += 1
    }

    // Returns the entries whose hash is `hash`, to visit with `for`.
    #[Swag.Inline]
    mtd const probe(hash: u32)->InternProbe => {me, hash}

    private mtd place(slot: u64)
    {
        let mask = cast(u32, .slots.count) - 1
        var at   = cast(u32, slot >> 32) & mask
        while .slots[at]
        {
            at = (at + 1) & mask
        }

        .slots[at] = slot
    }

    private mtd grow()
    {
        const FirstCount = 256_u64
        let previous = #move .slots
        .slots.resize(Math.max(previous.count * 2, FirstCount))
        Memory.clear(.slots.storage(), .slots.count * #sizeof(u64))
        for slot in previous where slot
        {
            .place(slot)
        }
    }
}

// The candidates of one lookup in [[InternSlots]].
struct InternProbe
{
    slots: *const InternSlots
    hash:  u32
}

impl InternProbe
{
    #[Swag.Macro]
    mtd const opVisit!{ptr: bool}(stmt: #code(index: u32))
    {
        if not .slots.used
        {
            return
        }

        let table = .slots.slots.storage()
        let mask  = cast(u32, .slots.slots.count) - 1
        var at    = .hash & mask
        while table[at]
        {
            let slot = table[at]
            at = (at + 1) & mask
            if cast(u32, slot >> 32) == .hash
            {
                #inject(stmt, index = cast(u32, slot & Swag.U32.Max) - 1)
            }
        }
    }
}
