#global #[Swag.StrictSafety]
#global #[Swag.LevelOrder("Low", "High")]
#global private
using Core

// The lock that is the first field of a global has the level of its field, as when a pointer leads to it.

struct First
{
    #[Swag.Level("Low")]
    lock: Swag.Mutex
}

struct Second
{
    #[Swag.Level("High")]
    lock: Swag.Mutex
}

var g_Low:  First
var g_High: Second

func wrongOrder()
{
    Swag.scopedLock(ref g_High.lock)
    Swag.scopedLock(ref g_Low.lock)     // swc-expected-error {{strict_err_lock_order}}
}

// Right.
func inOrder()
{
    Swag.scopedLock(ref g_Low.lock)
    Swag.scopedLock(ref g_High.lock)
}

// Right: the signature names the level that the field has.
func locksLow()
    where locks Low
{
    Swag.scopedLock(ref g_Low.lock)
}
