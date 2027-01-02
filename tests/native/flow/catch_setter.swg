#global private
#global #[Swag.StrictSafety]

struct SetterValue
{
    text:    maybe string
    padding: [40] u8
}

impl SetterValue
{
    #[Swag.Implicit, Swag.Inline]
    mtd const opCast()->maybe string
    {
        Swag.assert(.padding[39] == (.text == null ? 0 : 91))
        return .text
    }

    #[Swag.Implicit]
    mtd opSet(value: maybe string)
    {
        .text = value
    }

    mtd opPostCopy() {}
    mtd opDrop()
    {
        .text = null
    }
}

#[Swag.NoInline]
func produceSetterValue(failing: bool)->SetterValue fail
{
    if failing
    {
        fail 73_s32
    }
    var result: SetterValue
    result.text        = "setter value"
    result.padding[39] = 91
    return result
}

struct SetterReceiver
{
    value: SetterValue
}

impl SetterReceiver
{
    #[Swag.NoInline]
    mtd direct(failing: bool)->bool fail
    {
        var errorOutcome: Swag.Error
        .value = catch produceSetterValue(failing) into errorOutcome orelse SetterValue{}
        let error = errorOutcome.value()
        if error is s32 as number
        {
            Swag.assert(deref number == 73)
            Swag.assert(.value.text == null)
            return false
        }
        Swag.assert(error == null)
        Swag.assert(.value.text == "setter value")
        return true
    }

    #[Swag.NoInline]
    mtd staged(failing: bool)->bool fail
    {
        var errorOutcome: Swag.Error
        let value = catch produceSetterValue(failing) into errorOutcome orelse SetterValue{}
        let error = errorOutcome.value()
        if error is s32 as number
        {
            Swag.assert(deref number == 73)
            Swag.assert(value.text == null)
            return false
        }
        Swag.assert(error == null)
        .value = value
        Swag.assert(.value.text == "setter value")
        return true
    }
}

#test
{
    var receiver: SetterReceiver
    Swag.require(expect receiver.direct(false))
    Swag.require(not expect receiver.direct(true))
    Swag.require(expect receiver.direct(false))
}

#test
{
    var receiver: SetterReceiver
    Swag.require(expect receiver.staged(false))
    Swag.require(not expect receiver.staged(true))
    Swag.require(expect receiver.staged(false))
}
