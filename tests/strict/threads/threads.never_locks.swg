#global #[Swag.StrictSafety, Swag.NeverLocks]
#global #[Swag.LevelOrder("Low", "High")]
#global public
using Core

// `Swag.NeverLocks` gives `never locks` to each function of the file that says nothing about the locks.

#[Swag.Level("Low")]
private var g_Lock: Swag.Mutex

#[Swag.GuardedBy("g_Lock")]
private var g_Count: u32

func takesOne()
{
    Swag.scopedLock(ref g_Lock)     // swc-expected-error {{strict_err_effect}}
    g_Count += 1
}

func callsOneThatDoes()->void => tellsIt()     // swc-expected-error {{strict_err_effect}}

private func isPrivate()
{
    Swag.scopedLock(ref g_Lock)     // swc-expected-error {{strict_err_effect}}
    g_Count += 1
}

func runsAnything(work: func())->void => work()     // swc-expected-error {{strict_err_effect}}

// Right.
func isSmall(value: u32)->bool => value < 10

// Right: its own clause counts.
func tellsIt()
    where locks Low
{
    Swag.scopedLock(ref g_Lock)
    g_Count += isSmall(g_Count) ? 1_u32 : 0
}

// Right: the caller holds the lock.
func isUnderTheLock()
    where locks Low
{
    Swag.scopedLock(ref g_Lock)
    if isSmall(g_Count)
    {
        g_Count = 0
    }
}
