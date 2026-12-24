#global private

// Real-life example: a delivery workload forecast exposes several traversal
// modes over weekday fields. Forward iteration sums the week, a pair view
// visit inspects adjacent days, and by-address iteration rebalances capacity.

struct WorkloadForecast
{
    monday:    s32
    tuesday:   s32
    wednesday: s32
    thursday:  s32
    friday:    s32
}

#[Swag.Opaque]
struct WorkloadPairs
{
    source: *const WorkloadForecast
}

impl WorkloadPairs
{
    #[Swag.Macro]
    mtd const opVisit!{ptr: bool}(stmt: #code(today: s32, nextDay: s32))
        where not ptr
    {
        #inject(stmt, today = .source.monday, nextDay = .source.tuesday)
        #inject(stmt, today = .source.tuesday, nextDay = .source.wednesday)
        #inject(stmt, today = .source.wednesday, nextDay = .source.thursday)
        #inject(stmt, today = .source.thursday, nextDay = .source.friday)
    }
}

impl WorkloadForecast
{
    #[Swag.Macro]
    mtd opVisit!{ptr: bool}(stmt: #code(item, index: u64))
    {
        #static if ptr
        {
            #inject(stmt, item = cast(*s32, ref (me.monday)), index = 0_u64)
            #inject(stmt, item = cast(*s32, ref (me.tuesday)), index = 1_u64)
            #inject(stmt, item = cast(*s32, ref (me.wednesday)), index = 2_u64)
            #inject(stmt, item = cast(*s32, ref (me.thursday)), index = 3_u64)
            #inject(stmt, item = cast(*s32, ref (me.friday)), index = 4_u64)
        }
        else
        {
            for idx in 5
            {
                var visitItem: s32
                switch idx
                {
                case 0: visitItem = me.monday
                case 1: visitItem = me.tuesday
                case 2: visitItem = me.wednesday
                case 3: visitItem = me.thursday
                case 4: visitItem = me.friday
                }

                #inject(stmt, item = visitItem, index = idx)
            }
        }
    }

    #[Swag.Macro]
    mtd const opVisit!{ptr: bool}(stmt: #code(item: s32, index: u64))
        where not ptr
    {
        for idx in 5
        {
            var visitItem: s32
            switch idx
            {
            case 0:  visitItem = me.monday
            case 1:  visitItem = me.tuesday
            case 2:  visitItem = me.wednesday
            case 3:  visitItem = me.thursday
            default: visitItem = me.friday
            }

            #inject(stmt, item = visitItem, index = idx)
        }
    }

    mtd const pairs()->WorkloadPairs
    {
        return {source: me}
    }
}

func totalStops(forecast: WorkloadForecast)->s32
{
    var total: s32
    for stops in forecast
    {
        total += stops
    }
    return total
}

func adjacentSignature(forecast: WorkloadForecast)->s32
{
    var signature: s32
    for today, nextDay in forecast.pairs()
    {
        signature = signature * 100 + (nextDay - today + 50)
    }
    return signature
}

func maxAdjacentRise(forecast: WorkloadForecast)->s32
{
    var best = -1000
    for today, nextDay in forecast.pairs()
    {
        let delta = nextDay - today
        if delta > best
        {
            best = delta
        }
    }
    return best
}

// Forecast operations over a struct-backed week with forward, pair-view, and
// by-address custom element-iteration passes.
#test
{
    var forecast = WorkloadForecast{
        monday: 24,
        tuesday: 28,
        wednesday: 32,
        thursday: 29,
        friday: 35
        }

    Swag.require(totalStops(forecast) == 148)
    Swag.require(adjacentSignature(forecast) == 54544756)
    Swag.require(maxAdjacentRise(forecast) == 6)

    for ref stops, day in forecast
    {
        if day == 2_u64
        {
            deref stops -= 3
        }
        else
        {
            if day == 4_u64
            {
                deref stops -= 5
            }
            else
            {
                if day < 2_u64
                {
                    deref stops += 2
                }
            }
        }
    }

    Swag.require(forecast.monday == 26)
    Swag.require(forecast.tuesday == 30)
    Swag.require(forecast.wednesday == 29)
    Swag.require(forecast.thursday == 29)
    Swag.require(forecast.friday == 30)
    Swag.require(totalStops(forecast) == 144)
    Swag.require(adjacentSignature(forecast) == 54495051)
    Swag.require(maxAdjacentRise(forecast) == 4)
}
