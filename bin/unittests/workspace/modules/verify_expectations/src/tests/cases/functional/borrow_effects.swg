#global if #command == Swag.CompilerCommand.Test
#global private

using Core, StaticApi

struct RetainingText
{
    text: string = ""
}

impl RetainingText
{
    #[Swag.Implicit]
    mtd opSet(text: string)
    {
        .text = text
    }

    mtd opPostMove() {}
}

func castRetainingViewIntoOwner()->RetainingText
{
    var bytes: [4] u8
    bytes[0] = 'x'_u8
    return cast(RetainingText, cast(string, bytes))     // swc-expected-error {{sanity_err_borrow_owning_cast}}
}

func initializeOwnerFromBorrow(text: string)->RetainingText
{
    var owned: RetainingText = text     // swc-expected-error {{sanity_err_borrow_owning_cast}}
    return owned
}

func insertRetainingViewIntoArray()
{
    var bytes: Array!{u8}
    bytes.add('x'_u8)
    var owners: Array!{RetainingText}
    owners.add(cast(string, bytes.toSlice()))     // swc-expected-error {{sanity_err_borrow_owning_cast}}
    bytes.free()
    Swag.require(owners[0].text == "x")
}

// The standard string setter copies the source even when the argument is a borrowed cast.
#test
{
    var bytes: Array!{u8}
    bytes.add('x'_u8)
    var strings: Array!{String}
    strings.add(cast(string, bytes.toSlice()))
    bytes.free()
    Swag.require(strings[0] == "x")
}

// Imported interface summaries must preserve the selected implementation's effects.
func importedNonRetainingInterfaceKeepsInlineViewLocal()
{
    var writer:   DepBorrowNonRetainingWriter
    var callback: DepBorrowWriter = writer
    var bytes:    [8] u8
    bytes[0] = 's'_u8
    let text: string = cast(string, bytes)

    callback.print(text)
    Swag.require(writer.calls == 1)
}

#test
{
    importedNonRetainingInterfaceKeepsInlineViewLocal()
}

func importedRetainingInterfaceRejectsInlineView()
{
    var writer:   DepBorrowRetainingWriter
    var callback: DepBorrowWriter = writer
    var bytes:    [8] u8     // swc-expected-note {{sema_note_borrow_source_declared_here}}
    bytes[0] = 's'_u8
    let text: string = cast(string, bytes)

    callback.print(text)     // swc-expected-error {{sanity_err_borrow_escape}}
}

// An imported scalar reader has no ambient observation, even though its masks are all zero.
#[Swag.NoInline]
func clearAfterImportedReader(holder: *DepBorrowContainer, value: *s32)
{
    var counter = 0
    holder.slot = value
    discard depBorrowSummaryRead(ref counter)
    holder.slot = null
}

func callImportedReaderWithLocal(holder: *DepBorrowContainer)
{
    var value = 7
    clearAfterImportedReader(holder, ref value)
}

#test
{
    var holder: DepBorrowContainer
    callImportedReaderWithLocal(ref holder)
    Swag.require(holder.slot == null)
}

// The body stores this argument even though its source annotation claims no retention.
func importedAnnotatedStore()
{
    var value = 7
    depBorrowAnnotatedStash(ref value)     // swc-expected-error {{sanity_err_borrow_escape}}
}

#[Swag.NoInline]
func clearAfterImportedObserver(holder: *DepBorrowContainer, value: *s32)
{
    holder.slot = value
    depBorrowAnnotatedObserve()
    holder.slot = null
}

// The exported contract must retain the computed ambient effect over an explicit false.
func importedAnnotatedObserver(holder: *DepBorrowContainer)
{
    depBorrowSetObservedOwner(holder)
    var value = 7
    clearAfterImportedObserver(holder, ref value)     // swc-expected-error {{sanity_err_borrow_escape}}
}

#[Swag.NoInline]
func clearAfterLegacyObserver(holder: *DepBorrowContainer, value: *s32)
{
    holder.slot = value
    depBorrowLegacyObserver()
    holder.slot = null
}

func importedLegacyObserver(holder: *DepBorrowContainer)
{
    var value = 7
    clearAfterLegacyObserver(holder, ref value)     // swc-expected-error {{sanity_err_borrow_escape}}
}
