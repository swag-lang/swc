#global #[Swag.StrictSafety]
#global private

using Swag

#test
{
    let negative   = Swag.catchPanic(func||() { discard Time.Duration.fromSeconds(-0.5) })
    let infinite   = Swag.catchPanic(func||() { discard Time.Duration.fromSeconds(Swag.F64.Inf) })
    let notANumber = Swag.catchPanic(func||() { discard Time.Duration.fromSeconds(Swag.F64.NaN) })

    Swag.require(negative.raised)
    Swag.require(infinite.raised)
    Swag.require(notANumber.raised)
}

#test
{
    let tooLarge = Swag.catchPanic(func||()
    {
        discard Time.Duration.fromMilliseconds(Swag.U64.Max).milliseconds()
    })
    Swag.require(tooLarge.raised)
}

#test
{
    var invalid = Time.Duration.fromSeconds(1)
    #[Swag.Trusted("Writes the seconds of a duration, one 'f64', to make a value that its functions never build")]
    {
        let seconds = cast(*f64, ref invalid)
        deref seconds = -1
    }


    let failure = Swag.catchPanic(func|ref invalid|()
    {
        discard invalid.milliseconds()
    })
    Swag.require(failure.raised and failure.message() == "duration is invalid")
}

#test
{
    var infinite        = Time.Duration.fromSeconds(1)
    #[Swag.Trusted("Writes the seconds of a duration, one 'f64', to make a value that its functions never build")]
    {
        let infiniteSeconds = cast(*f64, ref infinite)
        deref infiniteSeconds = Swag.F64.Inf
    }

    let infiniteFailure = Swag.catchPanic(func|ref infinite|()
    {
        discard infinite.milliseconds()
    })

    var notANumber = Time.Duration.fromSeconds(1)
    #[Swag.Trusted("Writes the seconds of a duration, one 'f64', to make a value that its functions never build")]
    {
        let nanSeconds = cast(*f64, ref notANumber)
        deref nanSeconds = Swag.F64.NaN
    }

    let nanFailure = Swag.catchPanic(func|ref notANumber|()
    {
        discard notANumber.milliseconds()
    })

    Swag.require(infiniteFailure.raised and infiniteFailure.message() == "duration is invalid")
    Swag.require(nanFailure.raised and nanFailure.message() == "duration is invalid")
}
