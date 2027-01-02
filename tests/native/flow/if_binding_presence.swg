#global private

#[Swag.NoInline]
func bindingText(initializations: *s32, present: bool)->maybe string
{
    deref initializations += 1
    return present ? "" : null
}

#[Swag.NoInline]
func bindingGuard(evaluations: *s32, passed: bool)->bool
{
    deref evaluations += 1
    return passed
}

#test
{
    var initializations = 0
    var guards = 0
    if let text = bindingText(ref initializations, true) where bindingGuard(ref guards, true)
    {
        Swag.require(text.count == 0)
    }
    else
    {
        Swag.require(false)
    }

    if let text = bindingText(ref initializations, false) where bindingGuard(ref guards, true)
    {
        Swag.require(false)
    }
    else
    {
        Swag.require(text == null)
    }

    if var text = bindingText(ref initializations, false) where bindingGuard(ref guards, true)
    {
        Swag.require(false)
    }
    else
    {
        Swag.require(text == null)
    }

    if var text = bindingText(ref initializations, true) where bindingGuard(ref guards, false)
    {
        Swag.require(false)
    }
    else
    {
        Swag.require(text != null and text.count == 0)
    }

    if const text: maybe string = null where bindingGuard(ref guards, true)
    {
        Swag.require(false)
    }
    else
    {
        Swag.require(text == null)
    }

    if const text: maybe string = "" where bindingGuard(ref guards, true)
    {
        Swag.require(text.count == 0)
    }
    else
    {
        Swag.require(false)
    }

    if const text: maybe string = "text" where bindingGuard(ref guards, text[0] == 't')
    {
        Swag.require(text.count == 4)
    }
    else
    {
        Swag.require(false)
    }

    Swag.require(initializations == 4 and guards == 4)
}

alias MaybeBoundCount = maybe *s32

func bindingNumber(value: *s32)->MaybeBoundCount         => value
func bindingEmptySlice(storage: [*] s32)->maybe [..] s32 => Swag.makeSlice(storage, 0)

#test
{
    var count = 0
    if let pointer = bindingNumber(ref count) where deref pointer == 0
    {
        deref pointer = 7
    }
    else
    {
        Swag.require(false)
    }
    Swag.require(count == 7)

    var storage: [1] s32
    if let slice = bindingEmptySlice(ref storage[0])
    {
        Swag.require(slice.count == 0)
    }
    else
    {
        Swag.require(false)
    }
}

#test
{
    let number: const any = 0_s32
    let other:  const any = "text"
    var guards = 0

    if number is s32 as value where bindingGuard(ref guards, deref value == 0)
    {
        Swag.require(deref value == 0)
    }
    else
    {
        Swag.require(false)
    }

    if other is s32 as value where bindingGuard(ref guards, deref value == 0)
    {
        Swag.require(false)
    }

    Swag.require(guards == 1)
}
