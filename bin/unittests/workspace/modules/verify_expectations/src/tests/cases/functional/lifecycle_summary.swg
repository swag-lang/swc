#global if #command == Swag.CompilerCommand.Test
#global private

using Core, StaticApi

// The FREES summary has to survive the module boundary: 'Memory.free' reaches
// 'Swag.IAllocator.free' inside 'core', and what the importing module reads is the
// 'Swag.BorrowSummary' the generated API carries. These cases judge the standard
// library's own allocation API, which is what user code actually writes.
#[Swag.Sanity(.Lifecycle, true)]
#test
{
    let buffer = cast([*] u8, Memory.alloc(16))
    buffer[0] = 1
    Memory.free(buffer, 16)          // swc-expected-note {{sanity_note_pointer_released_here}}
    Swag.require(buffer[0] == 1)     // swc-expected-error {{sanity_err_use_after_free}}
}

#[Swag.Sanity(.Lifecycle, true)]
#test
{
    let buffer = cast([*] u8, Memory.alloc(16))
    Memory.free(buffer, 16)     // swc-expected-note {{sanity_note_pointer_released_here}}
    Memory.free(buffer, 16)     // swc-expected-error {{sanity_err_double_free}}
}

// The copy names the same block across the boundary too.
#[Swag.Sanity(.Lifecycle, true)]
#test
{
    let buffer = cast([*] u8, Memory.alloc(16))
    let same   = buffer
    Memory.free(buffer, 16)        // swc-expected-note {{sanity_note_pointer_released_here}}
    Swag.require(same[0] == 0)     // swc-expected-error {{sanity_err_use_after_free}}
}

// Allocating, using and releasing once is what correct code looks like.
#[Swag.Sanity(.Lifecycle, true)]
#test
{
    let buffer = cast([*] u8, Memory.alloc(16))
    buffer[0] = 7
    let value = buffer[0]
    Memory.free(buffer, 16)
    Swag.require(value == 7)
}

// Control: the same fault with the release helper written here, so a silence above can
// be attributed to the imported summary rather than to the module.
#[Swag.Sanity(.Lifecycle, true)]
func localFree(ptr: *void, size: u64)
{
    var req: Swag.AllocatorRequest
    req.address = ptr
    req.size    = size
    let allocItf = unwrap Swag.getContext().allocator
    allocItf.free(&req)
}

#[Swag.Sanity(.Lifecycle, true)]
#test
{
    let buffer = cast([*] u8, Memory.alloc(16))
    buffer[0] = 3
    localFree(buffer, 16)            // swc-expected-note {{sanity_note_pointer_released_here}}
    Swag.require(buffer[0] == 3)     // swc-expected-error {{sanity_err_use_after_free}}
}

#[Swag.Sanity(.Lifecycle, true)]
#test
{
    depUafInitializeGlobalOwned()
    let old = depUafBorrowGlobalOwned()
    depUafReleaseGlobalOwned()     // swc-expected-note {{sanity_note_pointer_released_here}}
    Swag.require(old[] == 9)       // swc-expected-error {{sanity_err_use_after_free}}
}

#[Swag.Sanity(.Lifecycle, true)]
#test
{
    depUafInitializeGlobalOwned()
    let old = depUafBorrowGlobalOwned()
    depUafReleaseAndRestoreGlobalOwned() // swc-expected-note {{sanity_note_pointer_released_here}}
    Swag.require(old[] == 9)             // swc-expected-error {{sanity_err_use_after_free}}

    let stale = depUafBorrowGlobalOwned()
    Swag.require(stale[] == 9)           // swc-expected-error {{sanity_err_use_after_free}}
}

#[Swag.Sanity(.Lifecycle, true)]
#test
{
    depUafInitializeGlobalOwned()
    let old = depUafBorrowGlobalOwned()
    depUafReleaseAndReturnBeforeResetGlobalOwned(true) // swc-expected-note {{sanity_note_pointer_released_here}}
    Swag.require(old[] == 9)                           // swc-expected-error {{sanity_err_use_after_free}}

    let stale = depUafBorrowGlobalOwned()
    Swag.require(stale[] == 9)                         // swc-expected-error {{sanity_err_use_after_free}}
}

#[Swag.Sanity(.Lifecycle, true)]
#test
{
    depUafInitializeGlobalOwned()
    let old = depUafBorrowGlobalOwned()
    depUafReleaseThenMaybeResetGlobalOwned(false) // swc-expected-note {{sanity_note_pointer_released_here}}
    Swag.require(old[] == 9)                      // swc-expected-error {{sanity_err_use_after_free}}

    let stale = depUafBorrowGlobalOwned()
    Swag.require(stale[] == 9)                    // swc-expected-error {{sanity_err_use_after_free}}
}

#[Swag.Sanity(.Lifecycle, true)]
#test
{
    depUafInitializeGlobalOwned()
    let old = depUafBorrowGlobalOwned()
    catch
    {
        try depUafReleaseTryBeforeResetGlobalOwned() // swc-expected-note {{sanity_note_pointer_released_here}}
    }
    Swag.require(old[] == 9) // swc-expected-error {{sanity_err_use_after_free}}

    let stale = depUafBorrowGlobalOwned()
    Swag.require(stale[] == 9) // swc-expected-error {{sanity_err_use_after_free}}
}

#[Swag.Sanity(.Lifecycle, true)]
#test
{
    depUafInitializeGlobalOwned()
    let old = depUafBorrowGlobalOwned()
    depUafReplaceAndReleaseGlobalOwned() // swc-expected-note {{sanity_note_pointer_released_here}}
    Swag.require(old[] == 9)             // swc-expected-error {{sanity_err_use_after_free}}

    let current = depUafBorrowGlobalOwned()
    Swag.require(current[] == 12)
    Memory.free(current, #sizeof(s32))
}
