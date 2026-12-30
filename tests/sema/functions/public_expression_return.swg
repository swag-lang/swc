#global public

private func hidden(value: s32) => value + 1
internal func moduleOnly(value: s32) => hidden(value) * 2

func write(value: *s32)->void => record(value)

func record(value: *s32)
{
    func local(x: s32) => moduleOnly(x)
    deref value = select(local(2))
}

func select(value: s32)->s32
    when
    {
        func allowed() => true
        return allowed()
    }
    => value

#test
{
    var result: s32
    write(ref result)
    Swag.require(result == 6)
}
