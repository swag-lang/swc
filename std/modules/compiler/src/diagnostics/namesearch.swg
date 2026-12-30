#global #[Swag.StrictSafety]
#global internal

using Core

// Finds the word that a program or a command probably meant, for the errors about one that nothing knows.

// Letters that a mistyped name can have wrong. Shorter names have fewer.
private const MaxWrongLetters = 3_u64

// Names seen so far, and the closest one to what is written.
struct NameSearch
{
    text:     string          // What is written
    best:     string = ""     // Closest name, or nothing
    distance: u64    = Swag.U64.Max     // Number of letters to change to get from one to the other
}

impl NameSearch
{
    mtd add(name: string)
        where .best keeps name
    {
        // The number of letters alone can tell that the name is too far.
        let longest = Math.max(.text.count, name.count)
        if name.count == 0 or longest - Math.min(.text.count, name.count) > MaxWrongLetters
        {
            return
        }

        let distance = distanceBetween(cast([..] const u8, .text), cast([..] const u8, name))
        if distance < .distance
        {
            .distance = distance
            .best     = name
        }
    }

    // Returns the closest name when it is near enough for a mistyped one.
    mtd const result()->string
    {
        let longest = Math.max(.text.count, .best.count)
        let limit   = Math.max(1_u64, Math.min(MaxWrongLetters, longest / 3))
        return .text.count < 3 or .distance > limit ? "" : .best
    }
}

// Returns the number of letters to add, to remove, to change or to swap with the next one to make a text another one.
private func distanceBetween(left, right: [..] const u8)->u64
{
    var older, last, next: Array!{u64}
    for j in 0 to right.count
    {
        last.add(j)
    }

    older.resize(right.count + 1)
    next.resize(right.count + 1)
    for i in 1 to left.count
    {
        next[0] = i
        for j in 1 to right.count
        {
            let isSame = left[i - 1] == right[j - 1]
            next[j] = Math.min(Math.min(next[j - 1], last[j]) + 1, last[j - 1] + (isSame ? 0_u64 : 1_u64))
            if i > 1 and j > 1 and left[i - 1] == right[j - 2] and left[i - 2] == right[j - 1]
            {
                next[j] = Math.min(next[j], older[j - 2] + 1)
            }
        }

        swap(ref older, ref last)
        swap(ref last, ref next)
    }

    return last[right.count]
}
