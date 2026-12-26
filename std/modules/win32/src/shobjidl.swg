#global #[Swag.StrictSafety, Swag.NeverLocks]
#global export

alias SFGAOF = ULONG

#[Swag.Pack(1)]
struct SHITEMID
{
    public
    {
        cb:   USHORT
        abID: [1] BYTE
    }
}

#[Swag.Pack(1)]
struct ITEMIDLIST
{
    public mkid: SHITEMID
}

alias PIDLIST_ABSOLUTE  = maybe *ITEMIDLIST
alias PCIDLIST_ABSOLUTE = maybe *const ITEMIDLIST

// Opaque COM interface views used only as borrowed arguments of Shell operations.
#[Swag.Opaque]
struct IBindCtx { public lpVtbl: *const void }

#[Swag.Opaque]
struct IShellItemArray
{
    #[Swag.View]
    public lpVtbl: *IUnknownVtbl
}

// Shell file-operation interface. Unused slots preserve their ABI positions.
struct IFileOperation
{
    #[Swag.View]
    public lpVtbl: *IFileOperationVtbl
}

#[Swag.CallingConvention(.C)]
struct IFileOperationVtbl
{
    public
    {
        base:                    IUnknownVtbl
        Advise:                  maybe *void
        Unadvise:                maybe *void
        SetOperationFlags:       func(*IFileOperation, DWORD)->HRESULT
        SetProgressMessage:      maybe *void
        SetProgressDialog:       maybe *void
        SetProperties:           maybe *void
        SetOwnerWindow:          maybe *void
        ApplyPropertiesToItem:   maybe *void
        ApplyPropertiesToItems:  maybe *void
        RenameItem:              maybe *void
        RenameItems:             func(*IFileOperation, *IUnknown, LPCWSTR)->HRESULT
        MoveItem:                maybe *void
        MoveItems:               maybe *void
        CopyItem:                maybe *void
        CopyItems:               maybe *void
        DeleteItem:              maybe *void
        DeleteItems:             maybe *void
        NewItem:                 maybe *void
        PerformOperations:       func(*IFileOperation)->HRESULT
        GetAnyOperationsAborted: func(*IFileOperation, *BOOL)->HRESULT
    }
}
