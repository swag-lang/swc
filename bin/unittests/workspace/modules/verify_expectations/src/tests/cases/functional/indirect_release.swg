#global if #command == Swag.CompilerCommand.Test
#global private

using Core
using StaticApi

#[Swag.Sanity(.Lifecycle, true)]
#test
{
    let item = cast(*s32, Memory.alloc(#sizeof(s32)))
    deref item = 7
    var box: maybe *s32 = item
    depReleaseBox(ref box)           // swc-expected-note {{sanity_note_pointer_released_here}}
    Swag.require(deref item == 7)     // swc-expected-error {{sanity_err_use_after_free}}
}

#[Swag.Sanity(.Lifecycle, true)]
#test
{
    let item = cast(*s32, Memory.alloc(#sizeof(s32)))
    deref item = 8
    var box: maybe *s32 = item
    depReleaseBoxOuter(ref box)      // swc-expected-note {{sanity_note_pointer_released_here}}
    Swag.require(deref item == 8)     // swc-expected-error {{sanity_err_use_after_free}}
}

// An importer can forward the summary again without seeing the provider's body.
#[Swag.NoInline]
func importedReleaseBox(box: *maybe *s32) => depReleaseBoxOuter(box)

#[Swag.Sanity(.Lifecycle, true)]
#test
{
    let item = cast(*s32, Memory.alloc(#sizeof(s32)))
    deref item = 9
    var box: maybe *s32 = item
    importedReleaseBox(ref box)      // swc-expected-note {{sanity_note_pointer_released_here}}
    Swag.require(deref item == 9)     // swc-expected-error {{sanity_err_use_after_free}}
}

#[Swag.Sanity(.Lifecycle, true)]
#test
{
    let item = cast(*s32, Memory.alloc(#sizeof(s32)))
    deref item = 12
    var other: maybe *s32
    var box:   maybe *s32 = item
    depReleaseSecondBox(ref other, ref box)     // swc-expected-note {{sanity_note_pointer_released_here}}
    Swag.require(deref item == 12)            // swc-expected-error {{sanity_err_use_after_free}}
}

#[Swag.Sanity(.Lifecycle, true)]
#test
{
    var box: maybe *s32 = cast(*s32, Memory.alloc(#sizeof(s32)))
    depReleaseBoxOuter(ref box)
    Swag.require(box == null)
    box   = cast(*s32, Memory.alloc(#sizeof(s32)))
    deref box = 10
    Swag.require(deref box == 10)
    importedReleaseBox(ref box)
    Swag.require(box == null)

    // A different box argument must retain its independently allocated contents.
    var other: maybe *s32 = cast(*s32, Memory.alloc(#sizeof(s32)))
    deref unwrap other = 14
    box      = cast(*s32, Memory.alloc(#sizeof(s32)))
    depReleaseSecondBox(ref other, ref box)
    Swag.require(deref unwrap other == 14 and box == null)
    importedReleaseBox(ref other)
}
