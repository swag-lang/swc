#global internal
#global #[Swag.StrictSafety]

using Core

// Returns how many items of `bytes` bytes each an import may hold: `least` on any machine, and more on one with
// the memory for it.
//
// The limit keeps a damaged or hostile file from taking all the memory. It follows the physical memory and not
// the free one, so that a file always gives the same scene on one machine. The tests of the module have the
// limits of the smallest machine, so that a file that exceeds one fails on every host.
func hostLimit(least, bytes: u64)->u64
{
    #static if #command == Swag.CompilerCommand.Test
    {
        discard bytes
        return least
    }
    else
    {
        return Hardware.itemShare(least, bytes)
    }
}
