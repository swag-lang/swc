#global if #os == Swag.TargetOs.Windows
#global private
#global #[Swag.StrictSafety]

using Swag

#[Swag.Trusted("The system refuses a null timer and reads nothing")]
#test
{
    var errorOutcome: Swag.Error
    discard catch DeleteTimerQueueTimer(null, null, null) into errorOutcome
    let error = errorOutcome.value()
    Swag.require(error is SystemError)
}
