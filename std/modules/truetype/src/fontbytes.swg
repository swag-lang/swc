#global #[Swag.StrictSafety, Swag.NeverLocks]

using Swag, Core

// The place of a part of the bytes of a font.
//
// The tables of a face name their bytes this way, and read them through the face that keeps the bytes.
struct FontRange
{
    offset: u64
    count:  u64
}

impl FontRange
{
    // Requires `count` bytes from `offset` to lie within `bytes`.
    func inside(bytes: [..] const u8, offset, count: u64)->FontRange fail
    {
        try assertRange(bytes, offset, count)
        return {offset, count}
    }

    #[Swag.Inline]
    mtd const isEmpty()->bool => .count == 0

    // Returns the place, in the bytes of the font, of what this one names in the bytes of `table`.
    mtd const from(table: FontRange)->FontRange => .isEmpty() ? FontRange{} : {table.offset + .offset, .count}

    #[Swag.Inline]
    mtd const of(bytes: [..] const u8)->[..] const u8
        where result from bytes => bytes[.offset until .offset + .count]
}

// A part of the bytes of a font, which it keeps alive.
struct FontTable
{
    bytes: SharedBytes
    range: FontRange
}

impl FontTable
{
    func whole(bytes: SharedBytes)->FontTable => {bytes, {0, bytes.toSlice().count}}

    // Keeps a copy of `bytes`.
    func copy(bytes: [..] const u8)->FontTable
    {
        var owned: Array!{u8}
        owned.add(bytes)
        return whole(SharedBytes.create(#move owned))
    }

    #[Swag.Inline]
    mtd const view()->[..] const u8
        where result from me => .range.of(.bytes.toSlice())
}

// Finds the first glyph that has a name.
//
// It holds the numbers of the glyphs, and asks their owner for the names.
struct NameIndex
{
    const None = Swag.U32.Max     // Answer for a name that no glyph has.

    places: Array!{u32}     // Glyph index plus one at the place of its name or after it, or zero when the place is free.
}

impl NameIndex
{
    private mtd const placeOf(name: string, nameOf: func||(u32)->maybe string)->u64
    {
        let mask  = .places.count - 1
        var place = cast(u64, Hash.hash32(name)) & mask
        while .places[place] and (nameOf(.places[place] - 1) orelse "") != name
        {
            place = (place + 1) & mask
        }

        return place
    }

    // Indexes the glyphs below `count`. A glyph without a name is left out, and the first one of several keeps the name.
    func build(count: u32, nameOf: func||(u32)->maybe string)->NameIndex
    {
        var result: #returntype
        if not count
        {
            return result
        }

        result.places.resize(Math.roundUpToPowerOf2(cast(u64, count) * 2))
        for glyph in count
        {
            let name = nameOf(glyph)
            if not name
            {
                continue
            }

            let place = result.placeOf(name, nameOf)
            if not result.places[place]
            {
                result.places[place] = glyph + 1
            }
        }

        return result
    }

    // Returns the glyph that has a name, or `None`.
    mtd const find(name: string, nameOf: func||(u32)->maybe string)->u32
    {
        if .places.isEmpty() or not name.count
        {
            return None
        }

        let found = .places[.placeOf(name, nameOf)]
        return found ? found - 1 : None
    }
}
