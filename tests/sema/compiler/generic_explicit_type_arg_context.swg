#global export
using Swag

func nullPtr!{T}()->maybe *T
{
    return null
}

struct ListEntry!{T}
{
    public value: T
}

struct List!{T} {}

impl List
{
    #[Discardable]
    mtd insertAfter(node: maybe *ListEntry, value: T)->maybe *ListEntry
    {
        discard node
        let n = nullPtr!{ListEntry}()
        #assert(#typeof(n) == maybe *ListEntry!{T})
        let nn = unwrap n
        nn.value = value
        return n
    }
}

func semaTestGenericExplicitTypeArgContext()
{
    var values: List!{s32}
    var node:   maybe *ListEntry!{s32} = null
    discard values.insertAfter(node, 1)
}
