#global namespace Swag

// Holds a closure that owns what it captured with `#move`.
//
// This is the value of an expression such as `func|#move name|() { ... }`. It is called like the closure, as many
// times as needed, and releases what the closure owns at its end. It cannot be copied: hand it over with `#move`.
//
// ```swag
// var name  = String.from("a")
// let count = func|#move name|()->u64 => name.length
// Swag.assert(count() == 1)
// ```
#[Swag.NoCopy]
struct MovedFunc!{F}
{
    internal
    {
        body:    maybe F     // The closure; moveInto transfers ownership without clearing this field
        release: maybe func(*void)     // Releases what it captured, or null when nothing needs it
        settle:  maybe func(*void)     // Runs on what it captured once it moved, or null when nothing needs it
    }
}

impl MovedFunc
{
    mtd opDrop()
    {
        let release = .release
        .release = null
        if release
        {
            release(captureOf(ref .body))
        }
    }

    mtd opPostMove()
    {
        if let settle = .settle
        {
            settle(captureOf(ref .body))
        }
    }

    // Moves the closure to `target`, and returns what releases it there, or null when nothing needs it.
    internal mtd moveInto(target: *maybe F)->maybe (func(*void))
    {
        deref target = unwrap .body
        if let settle = .settle
        {
            settle(captureOf(target))
        }

        let release = .release
        .release = null
        .settle  = null
        return release
    }
}

// Returns the address of what a closure captured.
internal func captureOf(body: *void)->*void => ref cast(*ClosureValue, body).capture
