#global if #os == Swag.TargetOs.Windows
#global private
#global #[Swag.StrictSafety]

using Swag

#[Swag.Trusted("Each array of handles has the count that the wait gets, no event has a name, and each handle is closed once")]
#test
{
    let timer = CreateWaitableTimerExW(null, null, CREATE_WAITABLE_TIMER_HIGH_RESOLUTION, SYNCHRONIZE | TIMER_MODIFY_STATE)
    Swag.require(timer != null)
    defer CloseHandle(timer)
    let dueTime: LARGE_INTEGER = -10000
    let armed = SetWaitableTimer(timer, ref dueTime, 0, null, null, FALSE)
    Swag.require(armed != 0)
    let ready = expect MsgWaitForMultipleObjectsEx(1, ref timer, INFINITE, 0, 0)
    Swag.require(ready == WAIT_OBJECT_0)
}

#[Swag.Trusted("The event has no name, each array of handles has the count that the wait gets, and the handle is closed once")]
#test
{
    let event = expect CreateEventW(null, TRUE, TRUE, null)
    defer CloseHandle(event)
    let ready = expect MsgWaitForMultipleObjectsEx(1, ref event, 0, QS_ALLINPUT, MWMO_INPUTAVAILABLE)
    Swag.require(ready == WAIT_OBJECT_0)
    expect ResetEvent(event)
    let timeout = expect MsgWaitForMultipleObjectsEx(1, ref event, 0, 0, 0)
    Swag.require(timeout == WAIT_TIMEOUT)
    let empty = expect MsgWaitForMultipleObjectsEx(0, null, 0, 0, 0)
    Swag.require(empty == WAIT_TIMEOUT)

    let invalid = INVALID_HANDLE_VALUE
    var errorOutcome: Swag.Error
    discard catch MsgWaitForMultipleObjectsEx(1, ref invalid, 0, 0, 0) into errorOutcome
    let error = errorOutcome.value()
    Swag.require((error is SystemError))
}

#[Swag.Trusted("'animations' is the value that the action writes, and the unknown action reads nothing")]
#test
{
    var animations: BOOL
    expect SystemParametersInfoW(SPI_GETCLIENTAREAANIMATION, 0, ref animations, 0)
    Swag.require(animations == TRUE or animations == FALSE)
    var errorOutcome: Swag.Error
    catch SystemParametersInfoW(U32.Max, 0, null, 0) into errorOutcome
    let error = errorOutcome.value()
    Swag.require((error is SystemError))
    Swag.require(#sizeof(DWM_BLURBEHIND) == 24)
    Swag.require(#offsetof(DWM_BLURBEHIND.hRgnBlur) == 8)
    Swag.require(#sizeof(LASTINPUTINFO) == 8)
}
