#global private
#global #[Swag.StrictSafety]
#global #[Swag.LevelOrder("Low", "High")]

struct Cursor
{
    #[Swag.View]
    text: string
    #[Swag.Up]
    parent: maybe *Cursor
}

struct Guarded
{
    #[Swag.Level("Low")]
    lock: Swag.Mutex
    #[Swag.GuardedBy("lock")]
    count: u64
}

#[Swag.Level("High")]
var g_Lock: Swag.Mutex

#[Swag.GuardedBy("g_Lock")]
var g_Count: u64

func addTo(guarded: *Guarded)
{
    Swag.scopedLock(ref guarded.lock)
    Swag.scopedLock(ref g_Lock)
    guarded.count += 1
    g_Count       += guarded.count
}

#[Swag.Trusted("Only numbers go through it")]
func first(cursor: Cursor)->u8
{
    #[Swag.Trusted("The caller gives a text that is not empty")]
    {
        return cursor.text[0]
    }
}

#test
{
    Swag.require(first({text: "abc"}) == 'a'_u8)
}

#test
{
    var guarded: Guarded
    addTo(ref guarded)
    Swag.require(guarded.count == 1)
}
