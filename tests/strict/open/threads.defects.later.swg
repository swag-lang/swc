#global #[Swag.StrictSafety]
#global private
using Core

// Defects of this repository around locks, reduced to what was wrong.

struct Driver
{
    #[Swag.Level("Driver")]
    lock: Swag.Mutex
    #[Swag.GuardedBy("lock")]
    voices: Array!{u32}
}

// The list of the voices was moved without the lock that its other users take.
func takesVoices(driver: *Driver)->Array!{u32}
{
    return #move driver.voices     // swc-expected-error {{strict_err_unguarded_storage}}
}

// Right.
func takesVoicesUnderTheLock(driver: *Driver)->Array!{u32}
{
    Swag.scopedLock(ref driver.lock)
    var voices = #move driver.voices
    driver.voices = Array!{u32}{}
    return voices
}
