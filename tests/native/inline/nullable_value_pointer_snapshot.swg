#global private

var snapshotValue = 11_s32
var snapshotSource: maybe *const s32

#[Swag.NoInline]
func clearNullableSnapshotSource()
{
    snapshotSource = null
}

#[Swag.Inline]
func readNullableSnapshot(value: maybe *const s32)->s32
{
    clearNullableSnapshotSource()
    if not value
    {
        return -1
    }

    return deref value
}

#test
{
    snapshotSource = ref snapshotValue
    let snapshot = readNullableSnapshot(snapshotSource)
    Swag.require(snapshot == 11)
    Swag.require(not snapshotSource)
}
