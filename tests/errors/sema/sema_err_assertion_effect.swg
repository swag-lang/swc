var assertionGlobal: s32
tls var assertionThread: s32

struct AssertionCounter
{
    value: s32
}

impl AssertionCounter
{
    mtd advance()->bool
    {
        .value += 1
        return .value != 0
    }

    mtd read()->bool => .value > 0
}

func setGlobal()->bool
{
    assertionGlobal = 1
    return true
}

func writeAlias(value: *s32)->bool
{
    let borrowed = value
    deref borrowed = 2
    return true
}

func forwardWrite(value: *s32)->bool => writeAlias(value)
func forwardGlobal()->bool => setGlobal()

func setThread()->bool
{
    assertionThread = 1
    return true
}

func makeLocation()->Swag.SourceCodeLocation
{
    discard setGlobal()
    return #curlocation
}

func printValue()->bool
{
    Swag.print(1)
    return true
}

func writeAt(values: [..] s32, index: u64)->bool
{
    values[index] = 3
    return true
}

func visitFirst(value: *s32, count: s32)->bool
{
    return count == 0 ? writeAlias(value) : visitSecond(value, count - 1)
}

func visitSecond(value: *s32, count: s32)->bool
{
    return count == 0 ? true : visitFirst(value, count - 1)
}

func makeMessage()->string
{
    discard setGlobal()
    return "invariant failed"
}

#[Swag.Safety(.Assert, true)]
func enabled()
{
    var counter: AssertionCounter
    Swag.assert(counter.advance()) // swc-expected-error {{sema_err_assertion_effect}}
    Swag.assert(forwardWrite(ref counter.value)) // swc-expected-error {{sema_err_assertion_effect}}
    Swag.assert(forwardGlobal()) // swc-expected-error {{sema_err_assertion_effect}}
    Swag.assert(setThread()) // swc-expected-error {{sema_err_assertion_effect}}
    Swag.assert(printValue()) // swc-expected-error {{sema_err_assertion_effect}}
    Swag.assert(visitSecond(ref counter.value, 3)) // swc-expected-error {{sema_err_assertion_effect}}
    var values: [2] s32
    Swag.assert(writeAt(values, 0)) // swc-expected-error {{sema_err_assertion_effect}}
}

#[Swag.Safety(.Assert, true)]
func enabledMessage()
{
    Swag.assert(false, makeMessage()) // swc-expected-error {{sema_err_assertion_effect}}
}

#[Swag.Safety(.Assert, true)]
func enabledLocation()
{
    Swag.assert(value: false, loc: makeLocation()) // swc-expected-error {{sema_err_assertion_effect}}
}

#[Swag.Safety(.Assert, false)]
func disabled()
{
    Swag.assert(forwardGlobal()) // swc-expected-error {{sema_err_assertion_effect}}
}
