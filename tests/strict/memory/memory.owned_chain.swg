#global #[Swag.StrictSafety]
#global public
using Core

// What holds the first node of a chain owns the others through the links, which need no 'opDrop' of their own: the end of the first
// one says it all.

struct Link
{
    #[Swag.Owns]
    next:  maybe *Link
    value: u32
}

struct LooseLink
{
    #[Swag.View]
    next:  maybe *LooseLink
    value: u32
}

struct Chain
{
    #[Swag.Owns]
    first: maybe *Link
}

struct LooseChain
{
    #[Swag.Owns]
    first: maybe *LooseLink
}

impl Chain
{
    mtd opDrop()->void
        where ends .first => .release()

    // Right.
    mtd release()
        where ends .first
    {
        #[Swag.Trusted("Each node is freed once, after its link was read")]
        {
            var link = .first
            while link
            {
                let next = link.next
                freeBytes(cast(*void, link), #sizeof(Link))
                link = next
            }

            .first = null
        }
    }

    // Right.
    mtd const second()->maybe *const Link => .first ? .first.next : null
}

impl LooseChain
{
    mtd opDrop()->void
        where ends .first
        where ends any LooseLink => .release()

    mtd release()
        where ends .first
    {
        #[Swag.Trusted("Each node is freed once, after its link was read")]
        {
            var link = .first
            while link
            {
                let next = link.next
                freeBytes(cast(*void, link), #sizeof(LooseLink))     // swc-expected-error {{strict_err_missing_clause}}
                link = next
            }

            .first = null
        }
    }
}

func afterTheRelease(chain: *Chain)->u32
    where ends chain.first
{
    let link = chain.second()
    chain.release()
    return link ? link.value : 0     // swc-expected-error {{strict_err_ended_view}}
}

// Right: the other chain has its own nodes.
func besideTheRelease(chain, other: *Chain)->u32
    where ends chain.first
{
    let link = other.second()
    chain.release()
    return link ? link.value : 0
}
