#global private
func runtimeSetupWorks()->bool
{
    let cxt = Swag.getContext()
    if not cxt.allocator or not cxt.tempAllocator.capacity or not cxt.errorAllocator.capacity
    {
        return false
    }

    let ptr = cast(maybe [*] u8, cxt.tempAllocator.alloc(2))
    if not ptr
    {
        return false
    }

    ptr[0] = 7
    ptr[1] = 9
    return ptr[0] == 7 and ptr[1] == 9
}

#test
{
    Swag.require(runtimeSetupWorks())

    const V = #run runtimeSetupWorks()
    #assert(V)
}

#test
{
    func writeContextValue()->bool
    {
        Swag.getContext().user0 = 0xC0FFEE
        return true
    }

    func contextStartsClean()->bool
    {
        return Swag.getContext().user0 == 0
    }

    const A = #run writeContextValue()
    const B = #run contextStartsClean()
    #assert(A and B)
}
