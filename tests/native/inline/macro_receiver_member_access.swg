#global private

// A #[Macro] visitor with an explicit `const me` receiver, invoked with a
// receiver expression that is itself an elided member access (`.header.bag`).
// The macro body's own elided members (`if not .count`) must resolve against the
// caller's receiver expression: the binding must not leak the leaf field symbol
// (or the macro's raw `me` parameter) into the synthesized member access, since
// neither resolves standalone at codegen. The padding fields keep every
// interesting offset non-zero, so resolving against the wrong base address
// reads garbage instead of accidentally working.
struct VisitBag!{T}
{
    count:  u64
    buffer: maybe [*] T
}

impl VisitBag
{
    mtd set(items: [..] T)
    {
        .buffer = items.buffer
        .count  = items.count
    }

    #[Swag.Macro]
    func opVisit!{ptr: bool}(const me, stmt: #code(item, index: u64))
    {
        if not .count
        {
            return
        }
        let buffer = unwrap .buffer

        var scan = buffer - 1
        for idx in .count
        {
            scan += 1
            let visitIdx = idx

            #static if ptr
            {
                #inject(stmt, item = cast(*T, scan), index = visitIdx)
            }
            else
            {
                #inject(stmt, item = scan[0], index = visitIdx)
            }
        }
    }
}

struct VisitHeader
{
    headerPad: u64 = 0xAAAA
    bag:       VisitBag!{u64}
}

struct VisitKeeper
{
    keeperPad: u64 = 0xBBBB
    header:    VisitHeader
}

impl VisitKeeper
{
    mtd const total()->u64
    {
        var sum: u64
        for v in .header.bag
        {
            sum += v
        }
        return sum
    }

    mtd const firstAbove(limit: u64)->u64
    {
        for v in .header.bag where v > limit
        {
            return v
        }
        return 0
    }

    mtd scale(k: u64)
    {
        for ref v in .header.bag
        {
            deref v *= k
        }
    }
}

#test
{
    var storage: [3] u64 = [1, 2, 4]
    var kp:      VisitKeeper
    kp.header.bag.set(storage)
    Swag.require(kp.total() == 7)
    Swag.require(kp.firstAbove(1) == 2)
    kp.scale(10)
    Swag.require(kp.total() == 70)
}
