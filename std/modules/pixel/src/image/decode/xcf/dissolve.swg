#global #[Swag.StrictSafety, Swag.NeverLocks]

//! The reproducible XCF Dissolve coverage sequence.
#global namespace Xcf

using Swag, Core

private const DissolveWordCount = 624
private const DissolveRowCount  = 4096

internal struct DissolveRandom
{
    state:  [DissolveWordCount] u32
    cursor: u64
}

impl DissolveRandom
{
    #[Swag.Safety(.Overflow, false)]
    private mtd seed(key: u32)
    {
        .state[0] = key
        .cursor   = 0
        var word = key
        for index in 1 until DissolveWordCount
        {
            word = 1812433253 * (word ^ (word >> 30)) + cast(u32, index)
            .state[index] = word
        }
    }

    // MT19937 recurrence over the circular state, one word at a time.
    #[Swag.Inline]
    private mtd nextState()->u32
    {
        let next   = .cursor == DissolveWordCount - 1 ? 0_u64 : .cursor + 1
        let linked = .cursor < 227 ? .cursor + 397 : .cursor - 227
        let pair   = (.state[.cursor] & 0x80000000) | (.state[next] & 0x7FFFFFFF)
        let word   = .state[linked] ^ (pair >> 1) ^ ((pair & 1) ? 0x9908B0DF_u32 : 0_u32)
        .state[.cursor] = word
        .cursor         = next
        return word
    }

    #[Swag.Inline]
    private mtd nextWord()->u32
    {
        var word = .nextState()
        word ^= word >> 11
        word ^= (word << 7) & 0x9D2C5680
        word ^= (word << 15) & 0xEFC60000
        return word ^ (word >> 18)
    }

    internal mtd startRow(x, y: u64)
    {
        .seed(DissolveRows[y % DissolveRowCount])
        for _ in x
        {
            discard .nextState()
        }
    }

    #[Swag.Inline]
    internal mtd nextSample()->u32
    {
        var word = .nextWord()
        while word == U32.Max
        {
            word = .nextWord()
        }

        return word % 255
    }
}

private func makeDissolveRows()->[DissolveRowCount] u32
{
    var rows:   #returntype
    var random: DissolveRandom
    random.seed(314159265)
    for ref seed in rows
    {
        deref seed = random.nextWord()
    }

    return rows
}

private const DissolveRows = #run makeDissolveRows()
