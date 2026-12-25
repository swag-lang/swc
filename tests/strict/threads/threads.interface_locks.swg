#global #[Swag.StrictSafety]
#global private
#global #[Swag.LevelOrder("Low", "High")]
using Core

// What a value behind an interface locks is what the interface says.

struct Box
{
    #[Swag.Level("Low")]
    low: Swag.Mutex
    #[Swag.Level("High")]
    high: Swag.Mutex
}

interface IQuiet
{
    mtd quiet() where never locks;
    mtd high() where locks High;
    mtd anything();
}

struct Good
{
    #[Swag.View]
    box: *Box
}

impl IQuiet for Good
{
    mtd impl quiet() {}
    mtd impl high()
    {
        Swag.scopedLock(ref .box.high)
    }

    mtd impl anything()
    {
        Swag.scopedLock(ref .box.low)
    }
}

struct Bad
{
    #[Swag.View]
    box: *Box
}

impl IQuiet for Bad
{
    mtd impl quiet()
    {
        Swag.scopedLock(ref .box.high)     // swc-expected-error {{strict_err_missing_clause}}
    }

    mtd impl high()
    {
        Swag.scopedLock(ref .box.low)     // swc-expected-error {{strict_err_missing_clause}}
    }

    mtd impl anything() {}
}

func calls(box: *Box, object: IQuiet)
{
    Swag.scopedLock(ref box.low)
    object.quiet()
    object.high()
    object.anything()     // swc-expected-error {{strict_err_lock_order}}
}
