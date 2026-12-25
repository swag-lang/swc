#global private

using Swag

alias FieldAlias = FieldVisits

struct FieldVisits
{
    x: s32 = 10
    y: s32 = 20
    z: s32 = 30
}

impl FieldVisits
{
    #[Swag.Macro]
    func opVisit!{ptr: bool}(me, stmt: #code(item: s32, index: u64))
        where not ptr
    {

        for idx in 3
        {
            var visitItem: s32
            switch idx
            {
            case 0:  visitItem = me.x
            case 1:  visitItem = me.y
            default: visitItem = me.z
            }

            #inject(stmt, item = visitItem, index = idx)
        }
    }
}

struct BufferVisits
{
    values: [3] s32 = [3, 6, 9]
}

impl BufferVisits
{
    #[Swag.Macro]
    mtd opVisit!{ptr: bool}(stmt: #code(item, index: u64))
    {
        #static if ptr
        {
            for idx in 3
            {
                #inject(stmt, item = cast(*s32, ref (me.values[idx])), index = idx)
            }
        }
        else
        {
            for idx in 3
            {
                #inject(stmt, item = me.values[idx], index = idx)
            }
        }
    }
}

struct ReverseVisits
{
    values: [3] s32 = [1, 2, 3]
}

impl ReverseVisits
{
    #[Swag.Macro]
    mtd const opVisit!{ptr: bool}(stmt: #code(item: s32, index: u64))
        where not ptr
    {
        for idx in 3
        {
            #inject(stmt, item = me.values[idx], index = idx)
        }
    }

    mtd const reversed() => reverseSlice(me.values)
}

struct HiddenAliasVisits
{
    values: [3] s32 = [4, 5, 6]
}

struct FieldPointerVisits
{
    first:  s32 = 1
    second: s32 = 2
    third:  s32 = 3
}

struct PairVisits
{
    values: [4] s32 = [2, 4, 6, 8]
}

impl PairVisits
{
    mtd const pairs() => pairsView(me.values)
}

struct ConstPointerVisits
{
    values: [3] s32 = [7, 8, 9]
}

struct ReturnVisits
{
    values: [3] s32 = [4, 5, 6]
}

impl HiddenAliasVisits
{
    #[Swag.Macro]
    mtd const opVisit!{ptr: bool}(stmt: #code(item: s32, tens: s32, index: u64))
        where not ptr
    {
        for idx in 3
        {
            #inject(stmt, item = me.values[idx], tens = me.values[idx] * 10, index = idx)
        }
    }
}

impl FieldPointerVisits
{
    #[Swag.Macro]
    mtd opVisit!{ptr: bool}(stmt: #code(item, index: u64))
    {
        #static if ptr
        {
            #inject(stmt, item = cast(*s32, ref (me.first)), index = 0_u64)
            #inject(stmt, item = cast(*s32, ref (me.second)), index = 1_u64)
            #inject(stmt, item = cast(*s32, ref (me.third)), index = 2_u64)
        }
        else
        {
            for idx in 3
            {
                var visitItem: s32
                switch idx
                {
                case 0: visitItem = me.first
                case 1: visitItem = me.second
                case 2: visitItem = me.third
                }

                #inject(stmt, item = visitItem, index = idx)
            }
        }
    }
}

impl ConstPointerVisits
{
    #[Swag.Macro]
    mtd const opVisit!{ptr: bool}(stmt: #code(item, index: u64))
    {
        #static if ptr
        {
            for idx in 3
            {
                #inject(stmt, item = cast(*const s32, ref (me.values[idx])), index = idx)
            }
        }
        else
        {
            for idx in 3
            {
                #inject(stmt, item = me.values[idx], index = idx)
            }
        }
    }
}

impl ReturnVisits
{
    #[Swag.Macro]
    mtd const opVisit!{ptr: bool}(stmt: #code(item: s32))
        where not ptr
    {
        if not (.values).count
        {
            return
        }

        var remain = (.values).count
        scope(Up)
        for idx in (.values).count
        {
            scope(Down)
            {
                #inject(stmt, item = me.values[idx], break = break to Up, continue = break to Down)
            }

            remain -= 1
            if not remain
            {
                break
            }
        }
    }
}

func nativeForeachVisitReturn()->bool
{
    var values = ReturnVisits{}

    for value in values
    {
        if value == 6
        {
            return true
        }
    }

    return false
}

// A visited source reached through a call: the receiver is an lvalue, but re-expanding it
// per use would call again, and a body that only says '.count' names no 'me' at all.
struct CallSourceVisits
{
    values: [3] s32 = [7, 8, 9]
    count:  u64     = 3
}

impl CallSourceVisits
{
    #[Swag.Macro]
    func opVisit!{ptr: bool}(const me, stmt: #code(item, index: u64))
    {
        for idx in .count
        {
            #static if ptr
            {
                #inject(stmt, item = cast(*const s32, ref me.values[idx]), index = idx)
            }
            else
            {
                #inject(stmt, item = me.values[idx], index = idx)
            }
        }
    }
}

var g_CallSource:      CallSourceVisits
var g_CallSourceCalls: u64

func callSource()->*const CallSourceVisits
{
    g_CallSourceCalls += 1
    return g_CallSource
}

struct GenericScopedVisits!{T}
{
    const FIRST = 1_u64
    values: [3] T
}

impl GenericScopedVisits
{
    #[Swag.Macro]
    mtd const opVisit!{ptr: bool}(stmt: #code(item, index: u64))
        where not ptr
    {
        scope(Outer)
        for idx in 3
        {
            if idx < GenericScopedVisits.FIRST
            {
                continue
            }

            scope(Inner)
            {
                #inject(stmt, item = me.values[idx], index = idx, break = break to Outer, continue = break to Inner)
            }
        }
    }
}

#test
{
    var values:     FieldAlias
    var sumValues = 0
    var sumIndexes: u64

    for value, index in values
    {
        #assert(#typeof(value) == s32)
        #assert(#typeof(index) == u64)
        sumValues  += value
        sumIndexes += index
    }

    Swag.require(sumValues == 60)
    Swag.require(sumIndexes == 3)
}

#test
{
    var values = BufferVisits{}
    var acc    = 0

    for value, ordinal in values where value != 6
    {
        if ordinal == 0
        {
            continue
        }

        acc += value + cast(s32, ordinal)
        break
    }

    Swag.require(acc == 11)
}

#test
{
    var values = BufferVisits{}

    for ref value, ordinal in values
    {
        deref value += cast(s32, (ordinal + 1))
    }

    Swag.require(values.values[0] == 4)
    Swag.require(values.values[1] == 8)
    Swag.require(values.values[2] == 12)
}

#test
{
    var values = ReverseVisits{}
    var code   = 0
    var order: u64

    for value, index in (values).reversed()
    {
        code  = code * 10 + value
        order += index
    }

    Swag.require(code == 321)
    Swag.require(order == 3)
}

#test
{
    var values = ReverseVisits{}
    var code   = 0

    for value, index in (values).reversed()
    {
        #assert(#typeof(value) == s32)
        #assert(#typeof(index) == u64)
        code = code * 10 + value + cast(s32, index) - cast(s32, index)
    }

    Swag.require(code == 321)
}

#test
{
    var values = HiddenAliasVisits{}
    var count: u64
    var sum    = 0

    for _, _, index in values
    {
        count += 1
        sum   += cast(s32, index)
    }

    Swag.require(count == 3)
    Swag.require(sum == 3)
}

#test
{
    var values = HiddenAliasVisits{}
    var code   = 0
    var order: u64

    for value, _, index in values
    {
        #assert(#typeof(value) == s32)
        code  = code * 10 + value
        order += index
    }

    Swag.require(code == 456)
    Swag.require(order == 3)
}

#test
{
    var values = HiddenAliasVisits{}
    var sum    = 0

    for value, scaled, ordinal in values
    {
        #assert(#typeof(value) == s32)
        #assert(#typeof(scaled) == s32)
        sum += value + scaled + cast(s32, ordinal)
    }

    Swag.require(sum == 168)
}

#test
{
    let values = HiddenAliasVisits{}
    var sum    = 0

    for value, scaled, index in values
    {
        sum += value + scaled + cast(s32, index)
    }

    Swag.require(sum == 168)
}

#test
{
    var values     = FieldPointerVisits{}
    var mutatedSum = 0

    for ref value, ordinal in values
    {
        #assert(#typeof(value) == #type *s32)
        deref value += cast(s32, (ordinal + 1))
        mutatedSum  += deref value
    }

    Swag.require(values.first == 2)
    Swag.require(values.second == 4)
    Swag.require(values.third == 6)
    Swag.require(mutatedSum == 12)
}

#test
{
    var values    = PairVisits{}
    var signature = 0
    var order: u64

    for left, right, index in values.pairs()
    {
        #assert(#typeof(left) == s32)
        #assert(#typeof(right) == s32)
        #assert(#typeof(index) == u64)
        signature = signature * 100 + left * 10 + right
        order     += index
    }

    Swag.require(signature == 244668)
    Swag.require(order == 3)
}

#test
{
    let values = ConstPointerVisits{}
    var sum    = 0

    for ref value, ordinal in values
    {
        #assert(#typeof(value) == #type *const s32)
        sum += deref value + cast(s32, ordinal)
    }

    Swag.require(sum == 27)
}

#test
{
    Swag.require(nativeForeachVisitReturn())
}

#test
{
    g_CallSourceCalls = 0
    var sum = 0

    for ref value, ordinal in callSource()
    {
        #assert(#typeof(value) == #type *const s32)
        sum += deref value + cast(s32, ordinal)
    }

    Swag.require(sum == 27)
    Swag.require(g_CallSourceCalls == 1)
}

#test
{
    g_CallSourceCalls = 0
    var sum = 0

    for value in callSource()
    {
        sum += value
    }

    Swag.require(sum == 24)
    Swag.require(g_CallSourceCalls == 1)
}

#test
{
    let values:  GenericScopedVisits!{s32} = {values: [10, 20, 30]}
    var sum = 0
    var indexes: u64

    for value, ordinal in values
    {
        #assert(#typeof(value) == s32)
        #assert(#typeof(ordinal) == u64)
        sum     += value
        indexes += ordinal
    }

    Swag.require(sum == 50)
    Swag.require(indexes == 3)
}
