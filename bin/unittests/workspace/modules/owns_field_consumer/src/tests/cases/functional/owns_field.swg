#global if #command == Swag.CompilerCommand.Test
#global private

using Core, OwnsFieldProvider

// An imported owner keeps its declaration checks to its own module, and a view of its
// owning pointer survives a method that only regrows another buffer of the owner.
#[Swag.Sanity(.Lifecycle, true)]
func headerSurvivesGrowth(document: *Document)->s32
{
    let header = unwrap document.header
    document.addLine(3)
    return header.value
}

// The same view ends where the method releases that very field.
#[Swag.Sanity(.Lifecycle, true)]
func headerReadAfterDrop(document: *Document)->s32
{
    let header = unwrap document.header     // swc-expected-note {{sema_note_borrow_taken_here}}
    document.dropHeader()                   // swc-expected-error {{sanity_err_borrow_invalidated}}
    return header.value                     // swc-expected-note {{sema_note_borrow_read_here}}
}

// Replacing the payload ends it as well.
#[Swag.Sanity(.Lifecycle, true)]
func headerReadAfterSetup(document: *Document)->s32
{
    let header = unwrap document.header     // swc-expected-note {{sema_note_borrow_taken_here}}
    document.setup(9)                       // swc-expected-error {{sanity_err_borrow_invalidated}}
    return header.value                     // swc-expected-note {{sema_note_borrow_read_here}}
}

#test
{
    var document: Document
    document.setup(7)
    Swag.require(headerSurvivesGrowth(ref document) == 7)
    Swag.require(document.lines.count == 1)
}

// An owner whose drop is not part of the generated API is still accepted here.
#test
{
    var cache: Cache
    cache.fill(5)
    Swag.require(cache.value() == 5)
}
