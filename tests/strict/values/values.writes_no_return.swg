#global #[Swag.StrictSafety]
#global public
using Core

// What a function that never comes back writes is nothing for its caller.

var g_Count: Swag.AtomicValue!{u32}

#[Swag.NoReturn]
func stops(text: string)
{
    var message: String
    message.append(text)
    discard g_Count.add(1)
    Swag.panic(message.toString(), #curlocation)
}

func mayStop(text: string)
{
    if text.count != 0
    {
        stops(text)
    }

    discard g_Count.add(1)
}

private func mayStopHere(text: string)
{
    discard g_Count.add(1)
    if text.count != 0
    {
        stops(text)
    }
}

private func stopsHere(text: string)
{
    discard g_Count.add(1)
    stops(text)
}

func sizeOrGoOn(size: u64)->u64
    where never writes
{
    if size == 0
    {
        mayStop("size")     // swc-expected-error {{strict_err_effect}}
    }

    return size
}

func sizeOrGoOnHere(size: u64)->u64
    where never writes
{
    if size == 0
    {
        mayStopHere("size")     // swc-expected-error {{strict_err_effect}}
    }

    return size
}

func sizeNoPanic(size: u64)->u64
    where never panics
{
    if size == 0
    {
        stops("size")     // swc-expected-error {{strict_err_effect}}
    }

    return size
}

// Right.
func sizeOrStop(size: u64)->u64
    where never writes
{
    if size == 0
    {
        stops("size")
    }

    return size
}

// Right: the body of a private function says that nothing comes back.
func sizeOrStopHere(size: u64)->u64
    where never writes
{
    if size == 0
    {
        stopsHere("size")
    }

    return size
}
