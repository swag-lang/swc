#global private

// Real-life example: track inventory across four front-of-house bins and expose
// a custom element iteration over the struct itself through opVisit.

struct ShelfBins
{
    morning:   s32
    lunch:     s32
    afternoon: s32
    evening:   s32
}

#[Swag.Opaque]
struct ReversedShelfBins
{
    source: *const ShelfBins
}

impl ReversedShelfBins
{
    #[Swag.Macro]
    mtd const opVisit!{ptr: bool}(stmt: #code(item: s32, index: u64))
        where not ptr
    {
        #inject(stmt, item = .source.evening, index = 3_u64)
        #inject(stmt, item = .source.afternoon, index = 2_u64)
        #inject(stmt, item = .source.lunch, index = 1_u64)
        #inject(stmt, item = .source.morning, index = 0_u64)
    }
}

impl ShelfBins
{
    mtd const reversed()->ReversedShelfBins
    {
        return {source: me}
    }

    #[Swag.Macro]
    mtd opVisit!{ptr: bool}(stmt: #code(item, index: u64))
    {
        #static if ptr
        {

            #inject(stmt, item = cast(*s32, ref (me.morning)), index = 0_u64)
            #inject(stmt, item = cast(*s32, ref (me.lunch)), index = 1_u64)
            #inject(stmt, item = cast(*s32, ref (me.afternoon)), index = 2_u64)
            #inject(stmt, item = cast(*s32, ref (me.evening)), index = 3_u64)
        }
        else
        {

            for idx in 4
            {
                var visitItem: s32
                switch idx
                {
                case 0: visitItem = me.morning
                case 1: visitItem = me.lunch
                case 2: visitItem = me.afternoon
                case 3: visitItem = me.evening
                }

                #inject(stmt, item = visitItem, index = idx)
            }
        }
    }

    #[Swag.Macro]
    mtd const opVisit!{ptr: bool}(stmt: #code(item: s32, index: u64))
        where not ptr
    {

        for idx in 4
        {
            var visitItem: s32
            switch idx
            {
            case 0:  visitItem = me.morning
            case 1:  visitItem = me.lunch
            case 2:  visitItem = me.afternoon
            default: visitItem = me.evening
            }

            #inject(stmt, item = visitItem, index = idx)
        }
    }
}

func countUnits(bins: ShelfBins)->s32
{
    var total: s32
    for readUnits in bins
    {
        total += readUnits
    }
    return total
}

func reverseCode(bins: ShelfBins)->s32
{
    var code: s32
    for reverseUnits in (bins).reversed()
    {
        code = code * 10 + reverseUnits
    }
    return code
}

// Custom element iteration over struct fields with forward, reverse-view, and by-address passes
#test
{
    var bins = ShelfBins{morning: 2, lunch: 4, afternoon: 6, evening: 8}

    Swag.require(countUnits(bins) == 20)
    Swag.require(reverseCode(bins) == 8642)

    for ref writeUnits, slot in bins
    {
        if slot != 1_u64
        {
            deref writeUnits += 3 + cast(s32, slot)
        }
    }

    Swag.require(bins.morning == 5)
    Swag.require(bins.lunch == 4)
    Swag.require(bins.afternoon == 11)
    Swag.require(bins.evening == 14)
    Swag.require(countUnits(bins) == 34)
    Swag.require(reverseCode(bins) == 15145)
}
