#global #[Swag.StrictSafety]
#global private

// The number of parts is read and never written: a larger one would lead outside the storage.

func writesTheParts(pixels: [..] u32)
{
    var rows = Swag.partsOf(pixels, 4)
    rows.count = 100     // swc-expected-error {{sema_err_not_value_expr}}
}

func writesThePartition(order: [..] const u64)
{
    var parts = expect Swag.Partition.from(order)
    parts.count = 100     // swc-expected-error {{sema_err_not_value_expr}}
}

func writesTheField(pixels: [..] u32)
{
    var rows = Swag.partsOf(pixels, 4)
    rows.total = 100     // swc-expected-error {{sema_err_field_private}}
}

// Right.
func reads(pixels: [..] u32)->u64 => Swag.partsOf(pixels, 4).count()
