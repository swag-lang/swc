#global #[Swag.StrictSafety]
#global private

// A view that goes in a table at an index of the program can be in any element of this table.

func writesTheStorage(pixels: [..] u32)
{
    let none:  [..] u32     = []
    var parts: [4] [..] u32 = [none, none, none, none]
    for i in 4 { parts[i] = pixels; }
    let row = parts[1]
    var group: Swag.TaskGroup
    group.spawn(func|row|() { row[0] = 1; })
    pixels[0] = 1     // swc-expected-error {{strict_err_lent_storage}}
    catch group.join()
}

func readsItInATurn(pixels: [..] u32, at: u64)
{
    let none:  [..] u32     = []
    var parts: [4] [..] u32 = [none, none, none, none]
    parts[at] = pixels
    parallel for |const parts, pixels| i in 4
    {
        pixels[i] = parts[1][0]     // swc-expected-error {{strict_err_shared_write}}
    }
}

// Right.
func readsAnotherStorage(pixels: [..] u32, at: u64)
{
    let none:   [..] u32     = []
    var values: [4] u32
    var parts:  [4] [..] u32 = [none, none, none, none]
    parts[at] = pixels
    parallel for |ref values, const parts| i in 4
    {
        values[i] = parts[i][0]
    }
}
