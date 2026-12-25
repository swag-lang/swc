#global private

using Swag

alias VisitAlias = SemaFieldVisits

struct SemaFieldVisits
{
    x: s32 = 10
    y: s32 = 20
    z: s32 = 30
}

impl SemaFieldVisits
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

struct SemaBufferVisits
{
    values: [3] s32 = [3, 6, 9]
}

impl SemaBufferVisits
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

struct SemaHiddenAliasVisits
{
    values: [3] s32 = [4, 5, 6]
}

struct SemaFieldPointerVisits
{
    first:  s32 = 1
    second: s32 = 2
    third:  s32 = 3
}

struct SemaReverseVisits
{
    values: [3] s32 = [1, 2, 3]
}

struct SemaGenericReverseVisits!{T}
{
    values: [3] T
}

struct SemaPairVisits
{
    values: [4] s32 = [2, 4, 6, 8]
}

struct SemaConstPointerVisits
{
    values: [3] s32 = [7, 8, 9]
}

impl SemaHiddenAliasVisits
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

impl SemaFieldPointerVisits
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

impl SemaReverseVisits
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

impl SemaGenericReverseVisits
{
    #[Swag.Macro]
    mtd const opVisit!{ptr: bool}(stmt: #code(item, index: u64))
        where not ptr
    {

        for idx in 3
        {
            #inject(stmt, item = me.values[idx], index = idx)
        }
    }

    mtd const reversed() => reverseSlice(me.values)
}

impl SemaPairVisits
{
    mtd const pairs() => pairsView(me.values)
}

impl SemaConstPointerVisits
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

struct SemaGenericScopedVisits!{T}
{
    const FIRST = 1_u64
    values: [3] T
}

impl SemaGenericScopedVisits
{
    #[Swag.Macro]
    mtd const opVisit!{ptr: bool}(stmt: #code(item, index: u64))
        where not ptr
    {
        scope(Outer)
        for idx in 3
        {
            if idx < SemaGenericScopedVisits.FIRST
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

func semaTest001()
{
    var values = SemaBufferVisits{}
    for ref value, ordinal in values
    {
        #assert(#typeof(value) == #type *s32)
        #assert(#typeof(ordinal) == u64)
        var x = value
        discard x
    }
}

func semaTest002()
{
    var values = SemaReverseVisits{}

    for value, ordinal in (values).reversed()
    {
        #assert(#typeof(value) == s32)
        #assert(#typeof(ordinal) == u64)
        var x = value
        discard x
        var y = ordinal
        discard y
    }
}

func semaTest002b()
{
    var values: SemaGenericReverseVisits!{s32}
    values.values = [1, 2, 3]

    for value, ordinal in (values).reversed()
    {
        #assert(#typeof(value) == s32)
        #assert(#typeof(ordinal) == u64)
        var x = value
        discard x
        var y = ordinal
        discard y
    }
}

func semaTest003()
{
    var values = SemaHiddenAliasVisits{}

    for value, _, index in values
    {
        let ordinal = index
        var x       = ordinal
        discard x
        var y = value
        discard y
    }
}

func semaTest004()
{
    var values = SemaHiddenAliasVisits{}

    for _, _, index in values
    {
        #assert(#typeof(index) == u64)
        let ordinal = index
        var x       = ordinal
        discard x
    }
}

func semaTest005()
{
    var values = SemaHiddenAliasVisits{}

    for value, scaled, ordinal in values
    {
        #assert(#typeof(value) == s32)
        #assert(#typeof(scaled) == s32)
        var x = value
        discard x
        var y = scaled
        discard y
        var z = ordinal
        discard z
    }
}

func semaTest005b()
{
    let values = SemaHiddenAliasVisits{}

    for value, scaled, index in values
    {
        var x = value
        discard x
        var y = scaled
        discard y
        var z = index
        discard z
    }
}

func semaTest006()
{
    var values = SemaFieldPointerVisits{}

    for ref value, ordinal in values
    {
        #assert(#typeof(value) == #type *s32)
        var x = value
        discard x
        var y = ordinal
        discard y
    }
}

func semaTest007()
{
    var values = SemaPairVisits{}

    for left, right, index in values.pairs()
    {
        #assert(#typeof(left) == s32)
        #assert(#typeof(right) == s32)
        #assert(#typeof(index) == u64)
        var x = left
        discard x
        var y = right
        discard y
        var z = index
        discard z
    }
}

func semaTest008()
{
    let values = SemaConstPointerVisits{}

    for ref value, ordinal in values
    {
        #assert(#typeof(value) == #type *const s32)
        var x = value
        discard x
        var y = ordinal
        discard y
    }
}

func semaTest009()
{
    let values: SemaGenericScopedVisits!{s32} = {values: [10, 20, 30]}

    for value, ordinal in values
    {
        #assert(#typeof(value) == s32)
        #assert(#typeof(ordinal) == u64)
        var x = value
        discard x
        var y = ordinal
        discard y
    }
}

func semaTest010()
{
    var visits       = SemaReverseVisits{}
    var outside: s32 = 0
    var inside:  s32 = 0

    for value, i in visits
    {
        if not (i & 1)
        {
            outside += value
        }
        else
        {
            inside += value
        }
    }

    for i in 0 until 1
    {
        var x = i
        discard x
    }

    var total = outside + inside
    discard total
}
