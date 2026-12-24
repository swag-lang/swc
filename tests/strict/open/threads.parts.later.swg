#global #[Swag.StrictSafety]
#global private
using Core

// A splitter of the runtime gives each partition its own part, and the rest of the storage is of nobody meanwhile.

func fillsRows(pixels: [..] u32, width: u64)
{
    parallel for |pixels| row in Swag.partsOf(pixels, width)
    {
        for ref pixel in row
        {
            deref pixel = 1
        }
    }
}

func readsTheRowAbove(pixels: [..] u32, width: u64)
{
    parallel for |pixels| row, index in Swag.partsOf(pixels, width)
    {
        row[0] = pixels[index]     // swc-expected-error {{strict_err_shared_write}}
    }
}

// Right: it reads another storage.
func copiesRows(pixels: [..] u32, source: [..] const u32, width: u64)
{
    parallel for |pixels, source| row, index in Swag.partsOf(pixels, width)
    {
        row[0] = source[index]
    }
}
