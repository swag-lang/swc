#global private

struct NativeGenericSizeEntry!{T}
{
    hash:   u32
    first:  T
    second: s32
}

struct NativeGenericSizeBox!{T}
{
    entries: maybe [*] NativeGenericSizeEntry
}

alias NativeGenericSizeEntryAlias = NativeGenericSizeEntry

impl NativeGenericSizeBox
{
    #[Swag.NoInline]
    mtd byteCount(count: u64)->u64
    {
        #assert(#sizeof(NativeGenericSizeEntry!{T}) == #sizeof(NativeGenericSizeEntry!{s32}))
        #assert(#alignof(NativeGenericSizeEntry!{T}) == #alignof(NativeGenericSizeEntry!{s32}))
        #assert(#sizeof(NativeGenericSizeEntryAlias!{T}) == #sizeof(NativeGenericSizeEntry!{s32}))
        #assert(#alignof(NativeGenericSizeEntryAlias!{T}) == #alignof(NativeGenericSizeEntry!{s32}))
        return count * #sizeof(NativeGenericSizeEntry!{T}) + #alignof(NativeGenericSizeEntry!{T})
    }

    #[Swag.NoInline]
    mtd makeEntry(value: T)->NativeGenericSizeEntry
    {
        return {hash: 1, first: value, second: 2}
    }

    #[Swag.NoInline]
    mtd makeAliasedEntry(value: T)->NativeGenericSizeEntryAlias
    {
        return {hash: 3, first: value, second: 4}
    }
}

#test
{
    var box: NativeGenericSizeBox!{s32}
    let entry      = box.makeEntry(7)
    let aliasEntry = box.makeAliasedEntry(9)

    #assert(#offsetof(entry.hash) == 0)
    #assert(#offsetof(entry.first) == 4)
    #assert(#offsetof(entry.second) == 8)
    #assert(#offsetof(aliasEntry.hash) == 0)
    #assert(#offsetof(aliasEntry.first) == 4)
    #assert(#offsetof(aliasEntry.second) == 8)
    #assert(#typeof(entry) == NativeGenericSizeEntry!{s32})
    #assert(#typeof(aliasEntry) == NativeGenericSizeEntry!{s32})
    Swag.require(box.byteCount(4) == 52)
    Swag.require(entry.hash == 1)
    Swag.require(entry.first == 7)
    Swag.require(entry.second == 2)
    Swag.require(aliasEntry.hash == 3)
    Swag.require(aliasEntry.first == 9)
    Swag.require(aliasEntry.second == 4)
}
