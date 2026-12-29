#global #[Swag.StrictSafety]
#global private

// The function that a new thread of the system runs can wait: the system calls it there with no lock held. This is only known
// where the address of the function goes to the call that starts the thread.

#[Swag.CallingConvention(.C)]
alias Entry = func(maybe *void)->maybe *void

#[Swag.Foreign(module: "libc.so.6", link: "c", callconv: .C)]
{
    func pthread_create(thread: *u64, attributes: maybe *const void, entry: Entry, argument: maybe *void)->s32
    func atexit(function: Entry)->s32
}

var g_Kept: maybe Entry     // swc-expected-error {{strict_err_unguarded_storage}}

#[Swag.CallingConvention(.C)]
func waitingEntry(_: maybe *void)->maybe *void
    where waits
{
    var receiver: Swag.Receiver!{u32}
    discard catch receiver.receive() orelse 0
    return null
}

func start(thread: *u64)
{
    #[Swag.Trusted("The entry reads no argument")]
    {
        discard pthread_create(thread, null, ref waitingEntry, null)
    }
}

// Another function of the system can call it anywhere.
func atEnd()
{
    #[Swag.Trusted("The entry reads no argument")]
    {
        discard atexit(ref waitingEntry)     // swc-expected-error {{strict_err_missing_clause}}
    }
}

// What keeps the address calls it where it wants.
func startAndKeep(thread: *u64)
{
    #[Swag.Trusted("The entry reads no argument")]
    {
        let entry: Entry = ref waitingEntry
        g_Kept = entry     // swc-expected-error {{strict_err_missing_clause}}
        discard pthread_create(thread, null, entry, null)
    }
}
