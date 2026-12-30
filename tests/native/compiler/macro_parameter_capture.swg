#global private

#[Swag.Macro]
func readParameterCapture(input: u32 = 41)->u32
{
    let callback = func|input|()->u32
    {
        return input
    }
    return callback()
}

#[Swag.Macro]
func readPointerParameterCapture(pixelUserData: maybe *void = null)->maybe *void
{
    let callback = func|pixelUserData|()->maybe *void
    {
        return pixelUserData
    }
    return callback()
}

#test
{
    var callerValue: u32 = 17
    Swag.require(readParameterCapture(callerValue) == 17)
    Swag.require(readParameterCapture(29) == 29)
    Swag.require(readParameterCapture() == 41)
    Swag.require(readPointerParameterCapture(ref callerValue) == ref callerValue)
    Swag.require(readPointerParameterCapture(null) == null)
    Swag.require(readPointerParameterCapture() == null)
}

#[Swag.Macro]
func captureParallelParameter(pixelUserData: maybe *void = null)
{
    parallel for |pixelUserData| index in 8_u64
    {
        if pixelUserData != null
        {
            cast([*] u64, pixelUserData)[index] = index + 1
        }
    }
}

#test
{
    var values: [8] u64
    captureParallelParameter(ref values)
    for index in 8_u32
    {
        Swag.require(values[index] == index + 1)
    }
    captureParallelParameter()
}
