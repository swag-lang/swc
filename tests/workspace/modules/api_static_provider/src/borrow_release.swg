#global public

#[Swag.NoInline]
func depReleaseBox(box: *maybe *s32)
{
    if let item = deref box
    {
        var request: Swag.AllocatorRequest
        request.address = item
        request.size    = #sizeof(s32)
        Swag.getContext().allocator!.free(ref request)
        deref box = null
    }
}

#[Swag.NoInline]
func depReleaseBoxWrapper(box: *maybe *s32)->void => depReleaseBox(box)

#[Swag.NoInline]
func depReleaseBoxOuter(box: *maybe *s32)->void => depReleaseBoxWrapper(box)

#[Swag.NoInline]
func depReleaseSecondBox(_: *maybe *s32, box: *maybe *s32)->void => depReleaseBoxOuter(box)
