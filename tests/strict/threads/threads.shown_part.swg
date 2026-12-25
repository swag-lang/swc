#global #[Swag.StrictSafety]
#global private

// A part that a value gives is the storage that this value shows: a task that has the part has a piece of the storage.

struct Holder
{
    #[Swag.View]
    values: [..] u32
}

impl Holder
{
    mtd const from(index: u64)->[..] u32 => .values[index until .values.count]
}

func writesTheStorage(pixels: [..] u32)
{
    let rows = Swag.partsOf(pixels, 4)
    let row  = rows[0]
    var group: Swag.TaskGroup
    group.spawn(func|row|() { row[0] = 1; })
    pixels[0] = 2     // swc-expected-error {{strict_err_lent_storage}}
    catch group.join()
}

func writesTheVariable()
{
    var values: [8] u32
    let rows = Swag.partsOf(values, 4)
    let row  = rows[0]
    var group:  Swag.TaskGroup
    group.spawn(func|row|() { row[0] = 1; })
    values[0] = 2     // swc-expected-error {{strict_err_lent_storage}}
    catch group.join()
}

func splitsItTwice(pixels: [..] u32)
{
    let rows   = Swag.partsOf(pixels, 4)
    let others = Swag.partsOf(pixels, 2)
    let row    = rows[0]
    let other  = others[0]
    var group: Swag.TaskGroup
    group.spawn(func|row|() { row[0] = 1; })
    group.spawn(func|other|() { other[0] = 1; })     // swc-expected-error {{strict_err_shared_write}}
    catch group.join()
}

func throughAnotherType(pixels: [..] u32)
{
    let holder = Holder{pixels}
    let row    = holder.from(0)
    var group: Swag.TaskGroup
    group.spawn(func|row|() { row[0] = 1; })
    pixels[0] = 2     // swc-expected-error {{strict_err_lent_storage}}
    catch group.join()
}

func inALoop(pixels: [..] u32)
{
    let holder = Holder{pixels}
    let row    = holder.from(0)
    parallel for |row, pixels| index in 4
    {
        row[index] = pixels[index]     // swc-expected-error {{strict_err_shared_write}}
    }
}

// Right: the storages are apart.
func ofTwoStorages()
{
    var values, others: [8] u32
    let rows = Swag.partsOf(values, 4)
    let row  = rows[0]
    var group: Swag.TaskGroup
    group.spawn(func|row|() { row[0] = 1; })
    others[0] = 2
    catch group.join()
    values[0] = 3
}
