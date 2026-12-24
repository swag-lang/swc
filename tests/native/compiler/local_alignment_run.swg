#global private

#[Swag.Align(64)]
struct CompilerAlignedLocal
{
    values: [8]u64
}

#run
{
    var values: [2]CompilerAlignedLocal
    Swag.assert(cast(u64, ref values) % 64 == 0)
    Swag.assert(cast(u64, ref values[1]) % 64 == 0)
}

#test
{
    var value: CompilerAlignedLocal
    Swag.require(cast(u64, ref value) % 64 == 0)
}

const PersistentAlignedWords: [..] const u64 = #run
{
    var value: CompilerAlignedLocal
    Swag.assert(cast(u64, ref value) % 64 == 0)
    for ref entry, index in value.values
    {
        deref entry = 31 + index
    }
    return cast([..] const u64, value.values)
}

#test
{
    Swag.require(PersistentAlignedWords.count == 8)
    for entry, index in PersistentAlignedWords
    {
        Swag.require(entry == 31 + index)
    }
}
