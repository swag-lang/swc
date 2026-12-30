#global private

func fraction(divisor: s32)->s32 => 1 / divisor

func message(divisor: s32)->string
{
    return fraction(divisor) == 1 ? "one" : "another value"
}

func location(divisor: s32)->Swag.SourceCodeLocation
{
    if fraction(divisor) == 1
    {
        return #curlocation
    }

    return #curlocation
}

#[Swag.NoInline]
func defaultAssertions()->bool
{
    Swag.assert(fraction(1) == 1, message(0), location(0))
    return #safety(Swag.SafetyWhat.Assert)
}

#[Swag.Inline, Swag.Safety(.Assert, false)]
func disabledAssertions()->bool
{
    Swag.assert(fraction(0) == 1, message(0), location(0))
    Swag.assert(false)
    return #safety(Swag.SafetyWhat.Assert)
}

#[Swag.Inline, Swag.Safety(.Assert, true)]
func enabledAssertions()->bool
{
    Swag.assert(fraction(1) == 1, message(0), location(0))
    return #safety(Swag.SafetyWhat.Assert)
}

func scopedAssertions()->bool
{
    var enabled = false
    #[Swag.Safety(.Assert, false)]
    {
        Swag.assert(fraction(0) == 1, message(0))
        #[Swag.Safety(.Assert, true)]
        {
            Swag.assert(fraction(1) == 1, message(0))
            enabled = #safety(Swag.SafetyWhat.Assert)
        }
        Swag.assert(fraction(0) == 1)
    }
    return enabled
}

#[Swag.Safety(.Assert, false)]
func narrowedAssertion(value: maybe *s32)->s32
{
    Swag.assert(value != null)
    return deref value
}

#test
{
    const Default  = #run defaultAssertions()
    const Disabled = #run disabledAssertions()
    const Enabled  = #run enabledAssertions()
    const Scoped   = #run scopedAssertions()
    #assert(Default == (#command == Swag.CompilerCommand.Test or #cfg != "release"))
    #assert(not Disabled)
    #assert(Enabled)
    #assert(Scoped)
    #assert(#safety(Swag.SafetyWhat.Assert) == (#command == Swag.CompilerCommand.Test or #cfg != "release"))
    #assert(#safety(Swag.SafetyWhat.BoundCheck) == (#cfg != "release"))

    // Verification stays active in release without changing the functions' safety settings.
    if defaultAssertions() != Default
    {
        Swag.panic("default assertion setting", #curlocation)
    }
    if disabledAssertions()
    {
        Swag.panic("disabled assertion evaluated an argument", #curlocation)
    }
    if not enabledAssertions()
    {
        Swag.panic("enabled assertion evaluated its message or location", #curlocation)
    }
    if not scopedAssertions()
    {
        Swag.panic("scoped assertion override", #curlocation)
    }
    var value = 42
    if narrowedAssertion(ref value) != 42
    {
        Swag.panic("assertion narrowing", #curlocation)
    }
}

var messageCreated = 0
var messageDropped = 0

struct OwnedMessage
{
    value = 1
    // Force caller-owned return storage, as an owning string uses.
    padding: [32] u8
}
impl OwnedMessage
{
    mtd opDrop() { messageDropped += 1 }
    #[Swag.NoInline]
    mtd const text()->string => .value == 1 ? "owned message" : "other message"
    #[Swag.NoInline]
    mtd const condition()->bool => .value == 1
    #[Swag.Implicit]
    mtd const opCast()->string => "owned message"
}

func makeOwnedMessage()->OwnedMessage
{
    messageCreated += 1
    return {}
}

#[Swag.Safety(.Assert, true)]
#test
{
    messageCreated = 0
    messageDropped = 0
    Swag.require(true, makeOwnedMessage())
    Swag.require(messageCreated == 0 and messageDropped == 0)
}

// The condition's owner is evaluated and dropped even when diagnostic owners are skipped.
#[Swag.Safety(.Assert, true)]
#test
{
    messageCreated = 0
    messageDropped = 0
    Swag.require(makeOwnedMessage().condition(), makeOwnedMessage().text())
    Swag.require(messageCreated == 1 and messageDropped == 1)
}

#[Swag.NoInline, Swag.Safety(.Assert, true)]
func assertWithOwnedMessage(value: bool)
{
    Swag.require(value, makeOwnedMessage().text())
}

// A borrowed message view must not schedule a drop for its unevaluated owner.
#[Swag.Safety(.Assert, true)]
#test
{
    messageCreated = 0
    messageDropped = 0
    assertWithOwnedMessage(true)
    Swag.require(messageCreated == 0 and messageDropped == 0)
}
