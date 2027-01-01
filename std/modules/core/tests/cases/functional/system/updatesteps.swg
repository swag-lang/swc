#global #[Swag.StrictSafety]
#global private

using Swag

#test
{
    var progress: Env.UpdateProgress
    Swag.require(progress.percent() == 0)

    progress.report(Swag.U64.Max / 2, Swag.U64.Max)
    Swag.require(progress.percent() == 49)

    progress.report(Swag.U64.Max / 2 + 1, Swag.U64.Max)
    Swag.require(progress.percent() == 50)

    progress.report(Swag.U64.Max, Swag.U64.Max / 2)
    Swag.require(progress.percent() == 100)
}
