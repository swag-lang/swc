#global #[Swag.StrictSafety, Swag.NeverLocks]

//! Role: The static dictionary of Brotli and the transforms of its words (RFC 7932, appendices A and B).
#global namespace Compress.Brotli
#global private

using Core.Errors

const Words = #include("dictionary.bin")

internal const MinWordLength = 4_u32
internal const MaxWordLength = 24_u32

// Number of bits that select a word of each length, and where the words of that length start.
const WordBits:   [25] u8  = [0, 0, 0, 0, 10, 10, 11, 11, 10, 10, 10, 10, 10, 9, 9, 8, 7, 7, 8, 7, 7, 6, 6, 5, 5]
const WordStarts: [25] u32 = [0, 0, 0, 0, 0, 4096, 9216, 21504, 35840, 44032, 53248, 63488, 74752, 87040, 93696, 100864,
                              104704, 106752, 108928, 113536, 115968, 118528, 119872, 121280, 122016]

// Changes of a word between its prefix and its suffix. Smaller values omit that many last bytes, larger
// ones omit the first bytes.
const UppercaseFirst = 10_u32
const UppercaseAll   = 11_u32

// Every transform is a prefix, a change, and a suffix.
const Affixes: [50] string = [
    " ", ", ", " of the ", " of ", "s ", ".", " and ", " in ", "\"", " to ", "\">", "\n", ". ", "]", " for ", " a ",
    " that ", "'", " with ", " from ", " by ", "(", ". The ", " on ", " as ", " is ", "ing ", "\n\t", ":", "ed ",
    "=\"", " at ", "ly ", ",", "='", ".com/", ". This ", " not ", "er ", "al ", "ful ", "ive ", "less ", "est ",
    "ize ", "\u00A0", "ous ", " the ", "e ", ""]

const Transforms: [121][3] u8 = [
    [49, 0, 49], [49, 0, 0], [0, 0, 0], [49, 12, 49], [49, 10, 0], [49, 0, 47], [0, 0, 49], [4, 0, 0], [49, 0, 3],
    [49, 10, 49], [49, 0, 6], [49, 13, 49], [49, 1, 49], [1, 0, 0], [49, 0, 1], [0, 10, 0], [49, 0, 7], [49, 0, 9],
    [48, 0, 0], [49, 0, 8], [49, 0, 5], [49, 0, 10], [49, 0, 11], [49, 3, 49], [49, 0, 13], [49, 0, 14],
    [49, 14, 49], [49, 2, 49], [49, 0, 15], [49, 0, 16], [0, 10, 49], [49, 0, 12], [5, 0, 49], [0, 0, 1],
    [49, 15, 49], [49, 0, 18], [49, 0, 17], [49, 0, 19], [49, 0, 20], [49, 16, 49], [49, 17, 49], [47, 0, 49],
    [49, 4, 49], [49, 0, 22], [49, 11, 49], [49, 0, 23], [49, 0, 24], [49, 0, 25], [49, 7, 49], [49, 1, 26],
    [49, 0, 27], [49, 0, 28], [0, 0, 12], [49, 0, 29], [49, 20, 49], [49, 18, 49], [49, 6, 49], [49, 0, 21],
    [49, 10, 1], [49, 8, 49], [49, 0, 31], [49, 0, 32], [47, 0, 3], [49, 5, 49], [49, 9, 49], [0, 10, 1],
    [49, 10, 8], [5, 0, 21], [49, 11, 0], [49, 10, 10], [49, 0, 30], [0, 0, 5], [35, 0, 49], [47, 0, 2],
    [49, 10, 17], [49, 0, 36], [49, 0, 33], [5, 0, 0], [49, 10, 21], [49, 10, 5], [49, 0, 37], [0, 0, 30],
    [49, 0, 38], [0, 11, 0], [49, 0, 39], [0, 11, 49], [49, 0, 34], [49, 11, 8], [49, 10, 12], [0, 0, 21],
    [49, 0, 40], [0, 10, 12], [49, 0, 41], [49, 0, 42], [49, 11, 17], [49, 0, 43], [0, 10, 5], [49, 11, 10],
    [0, 0, 34], [49, 10, 33], [49, 0, 44], [49, 11, 5], [45, 0, 49], [0, 0, 33], [49, 10, 30], [49, 11, 30],
    [49, 0, 46], [49, 11, 1], [49, 10, 34], [0, 10, 33], [0, 11, 30], [0, 11, 1], [49, 11, 33], [49, 11, 21],
    [49, 11, 12], [0, 11, 5], [49, 11, 34], [0, 11, 12], [0, 10, 30], [0, 11, 34], [0, 10, 34]]

// Swaps the case of the UTF-8 character at the start of `text`, approximately, and returns its size.
func toUppercase(text: [..] u8)->u64
{
    let first = text[0]
    if first < 0xC0
    {
        if first >= 'a' and first <= 'z'
        {
            text[0] ^= 32
        }

        return 1
    }

    let size = first < 0xE0 ? 2_u64 : 3_u64
    if text.count >= size
    {
        text[size - 1] ^= size == 2 ? 32 : 5
    }

    return size
}

// Appends word `index` of the words of `length` bytes. The index also selects the transform.
internal func appendWord(result: *Array!{u8}, length, index: u32) fail
    where ends result
{
    let bits   = cast(u32, WordBits[length])
    let change = index >> bits
    if change >= Transforms.count
    {
        fail InvalidFormatError{"Brotli distance exceeds the static dictionary"}
    }

    let start     = cast(u64, WordStarts[length]) + cast(u64, index & ((1_u32 << bits) - 1)) * length
    let transform = Transforms[change]
    let kind      = cast(u32, transform[1])
    var word      = Words[start until start + length]
    if kind > UppercaseAll
    {
        word = word[Math.min(cast(u64, kind - UppercaseAll), word.count) to]
    }
    else if kind < UppercaseFirst
    {
        word = word[until word.count - Math.min(cast(u64, kind), word.count)]
    }

    result.add(cast([..] const u8, Affixes[transform[0]]))
    let first = result.count
    result.add(word)
    if kind == UppercaseFirst
    {
        discard toUppercase(result.toSlice()[first to])
    }
    else if kind == UppercaseAll
    {
        var at = first
        while at < result.count
        {
            at += toUppercase(result.toSlice()[at to])
        }
    }

    result.add(cast([..] const u8, Affixes[transform[2]]))
}
