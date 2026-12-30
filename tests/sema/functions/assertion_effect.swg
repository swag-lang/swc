tls var assertReading = 1

struct AssertionGauge
{
    value: s32
}

impl AssertionGauge
{
    mtd readsPositive()->bool => .value > 0

    mtd advance()->bool
    {
        .value += 1
        return .value > 0
    }
}

func freshWork()->bool
{
    var scratch: AssertionGauge
    return scratch.advance()
}

var dormantWrites: s32

func dormantWrite()->bool
{
    dormantWrites += 1
    return true
}

func dormantBranch()->bool
{
    if false
    {
        return dormantWrite()
    }

    return true
}

func dormantMessage()->string
{
    discard dormantWrite()
    return "a message that cannot run"
}

#[Swag.Safety(.Assert, true)]
func invariant(gauge: *AssertionGauge)
{
    Swag.assert(gauge.readsPositive() and freshWork() and assertReading > 0)
    Swag.assert(dormantBranch())
    Swag.assert(true or dormantWrite(), dormantMessage())
    if false
    {
        Swag.assert(dormantWrite())
    }
}

#[Swag.Safety(.Assert, false)]
#test
{
    var gauge = AssertionGauge{value: 1}
    invariant(ref gauge)
    Swag.require(gauge.advance())
    Swag.check(gauge.advance())
    Swag.require(gauge.value == 3 and dormantWrites == 0)
}
