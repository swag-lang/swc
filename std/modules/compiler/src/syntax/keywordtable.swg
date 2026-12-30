#global #[Swag.StrictSafety]
#global internal

using Core

// Recognizes a reserved word with one hash, one table load and one 16-byte comparison.
//
// Every reserved word fits 16 bytes, so a word is the vector of its bytes padded with zeros. The
// multipliers are searched at compile time until no two words share a slot, which leaves one
// candidate to compare and no chain to follow.
struct KeywordTable
{
    public lowFactor:  u64     // Multiplier of the first eight bytes
    public highFactor: u64     // Multiplier of the last eight bytes
    public slots:      [1024] TokenKind     // Candidate of each hash value
    public texts:      [TokenKind.count] [16] u8     // Padded spelling of each reserved word
}

impl KeywordTable
{
    // Longest reserved word the table can hold.
    const MaxLength = 16_u64

    private const HashShift = 54_u32

    #[Swag.Inline]
    mtd const slotOf(low, high: u64)->u64 => ((low * #wrap .lowFactor) ^ (high * #wrap .highFactor)) >> HashShift
}

private func isReservedWord(kind: TokenKind)->bool
{
    return kind != .SharpIdentifier and
           (kind.isKeyword() or kind.isType() or kind.isCompiler() or kind.isModifier())
}

private func placeWords(table: *KeywordTable)->bool
{
    for ref slot in table.slots
    {
        deref slot = .Identifier
    }

    for kind in TokenKind where isReservedWord(kind)
    {
        let bytes = table.texts[cast(u64, kind)]
        let low  = Slice.loadAt!{u64}(bytes)
        let high = Slice.loadAt!{u64}(bytes, #sizeof(u64))
        let slot = table.slotOf(low, high)
        if table.slots[slot] != .Identifier
        {
            return false
        }

        table.slots[slot] = kind
    }

    return true
}

private func buildKeywordTable()->KeywordTable
{
    var table: KeywordTable
    for kind in TokenKind where isReservedWord(kind)
    {
        let text = kind.spelling()
        for i in text.count
        {
            table.texts[cast(u64, kind)][i] = text[i]
        }
    }

    // A linear congruential walk from a seed known to succeed early.
    // Look for another seed when new words make it long: this one takes 126 turns.
    var state = 691_u64
    for
    {
        state            = state * #wrap 6364136223846793005 + #wrap 1442695040888963407
        table.lowFactor  = state | 1
        state            = state * #wrap 6364136223846793005 + #wrap 1442695040888963407
        table.highFactor = state | 1
        if placeWords(ref table)
        {
            return table
        }
    }
}

const Keywords: KeywordTable = #run buildKeywordTable()
