#global #[Swag.StrictSafety]
#global internal
#global namespace Semantic

using Core

// Holds paths about which something is known, in one bit each, so that a long condition can keep what it knew at each
// of its parts.
struct FactSet
{
    private words: Array!{u64}     // The path `n` is the bit `n & 63` of the word `n >> 6`
    private count: u32             // Number of paths
}

impl FactSet
{
    mtd const isEmpty()->bool => .count == 0

    mtd const contains(path: u32)->bool
    {
        let word = path >> 6
        return word < .words.count and (.words[word] >> (path & 63)) & 1 != 0
    }

    // Adds a path that may be there already.
    mtd add(path: u32)
        where ends .words
    {
        let word = path >> 6
        let bit  = 1_u64 << (path & 63)
        if word >= .words.count
        {
            .words.resize(word + 1)
        }

        if .words[word] & bit == 0
        {
            .words[word] |= bit
            .count       += 1
        }
    }

    // Removes a path that may not be there.
    mtd remove(path: u32)
    {
        if .contains(path)
        {
            .words[path >> 6] &= ~(1_u64 << (path & 63))
            .count -= 1
        }
    }

    // Keeps what is also in `other`.
    mtd intersect(other: *const FactSet)
    {
        if .isEmpty()
        {
            return
        }

        .count = 0
        for ref word, i in .words
        {
            deref word &= i < other.words.count ? other.words[i] : 0
            .count     += cast(u32, Swag.countOnes(deref word))
        }
    }

    // Removes what is in `less`, then adds what is in `more`.
    mtd replace(less, more: *const FactSet)
        where ends .words
    {
        if less.isEmpty() and more.isEmpty()
        {
            return
        }

        if .words.count < more.words.count
        {
            .words.resize(more.words.count)
        }

        .count = 0
        for ref word, i in .words
        {
            deref word &= i < less.words.count ? ~less.words[i] : Swag.U64.Max
            deref word |= i < more.words.count ? more.words[i] : 0
            .count     += cast(u32, Swag.countOnes(deref word))
        }
    }

    // Returns the first path after another one, or zero. The code between two calls can remove any of them.
    mtd const after(path: u32)->u32
    {
        var place = cast(u64, path) + 1
        while place >> 6 < .words.count
        {
            let word = .words[place >> 6] >> (place & 63)
            if word != 0
            {
                return cast(u32, place + Swag.trailingZeros(word))
            }

            place = ((place >> 6) + 1) << 6
        }

        return 0
    }

    // Visits the paths in their order. None can be removed meanwhile: see [[after]].
    #[Swag.Macro]
    mtd const opVisit!{ptr: bool}(stmt: #code(item: u32))
        when not ptr
    {
        scope(Up)
        for i in .count != 0 ? .words.count : 0
        {
            var word = .words[i]
            while word != 0
            {
                let path = cast(u32, i << 6) + cast(u32, Swag.trailingZeros(word))
                word &= word - 1
                scope(Down)
                {
                    #inject(stmt, item = path, break = break to Up, continue = break to Down)
                }
            }
        }
    }
}
