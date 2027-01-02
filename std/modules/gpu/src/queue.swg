#global #[Swag.StrictSafety]
#global public

using Core

// Queue of a device that runs submitted command lists, in submission order.
//
// Every device accepts the three kinds. A device without a separate compute or copy queue
// ([[Gpu.DeviceFeatures.asyncCompute]], [[Gpu.DeviceFeatures.transferQueue]]) runs their
// work on the graphics queue, still in submission order, so a program written for three queues
// runs unchanged on one.
enum QueueKind
{
    Graphics     // Draws, dispatches and copies.
    Compute      // Dispatches and copies, beside the graphics work.
    Transfer     // Copies only, such as streaming uploads, beside the graphics work.
}

// A point on the timeline of a queue, reached when the work of one submission is complete.
//
// The values of one queue increase with each submission. The zero ticket names no work and is
// always complete. A nonzero ticket belongs to the lifetime of the device that issued it.
// Vulkan backs a timeline with a timeline semaphore, Direct3D 12 with a fence.
struct SubmitTicket
{
    public
    {
        queue: QueueKind     // Queue the work ran on.
        value: u64           // Point on the queue's timeline, zero for no work.
    }

    internal issuer: u64
}

impl SubmitTicket
{
    // Reports whether the ticket names submitted work.
    mtd const isValid()->bool => .value != 0

    // Compares queue, value and issuer. Zero tickets all compare equal. A backend can
    // use tickets without an issuer, whose equality compares only their queue and value.
    // Use [[Gpu.ISubmissionTicketValidation]] to check that a device issued a ticket.
    mtd const opEquals(other: SubmitTicket)->bool
        where never locks
        => .value == other.value and (not .value or (.queue == other.queue and .issuer == other.issuer))

    // Reports whether both tickets name work from the same device lifetime.
    mtd const sameDevice(other: SubmitTicket)->bool
        => .isValid() and other.isValid() and .issuer != 0 and .issuer == other.issuer
}

// Optional verification of a ticket whose queue may still be running.
interface ISubmissionTicketValidation
{
    // Reports whether `ticket` is zero or names a submission issued by this device, without waiting.
    mtd ownsSubmissionTicket(ticket: SubmitTicket)->bool
}

// Optional nonblocking ticket polling that reports device errors.
interface ISubmissionTicketPolling
{
    // Reports whether `ticket` is complete.
    //
    // Fails with [[Core.Errors.BadParameterError]] for a nonzero ticket that this device never
    // issued. Also fails when the device reports an error while the submission is pending.
    mtd pollSubmissionTicket(ticket: SubmitTicket)->bool fail
}

// When the device began and ended translating one command list of a submission into the commands
// of its graphics API, in ticks of `Time.monotonicTicks`.
//
// A caller that balances the work it records across parallel jobs reads the translation cost of
// each list here, beside its own recording cost.
struct ListTiming
{
    public
    {
        begin: u64     // Translation start, zero when the device does not report it.
        end:   u64     // Translation end.
    }
}

impl ListTiming
{
    // Returns the ticks the translation took, zero when it was not reported.
    mtd const ticks()->u64 => .end > .begin ? .end - .begin : 0
}

// Caller-supplied serials that a backend can include in submission diagnostics.
struct SubmitTraceContext
{
    public
    {
        requestSerial: u64     // Host frame request, or zero when unspecified.
        renderSerial:  u64     // Render submission containing this GPU work, or zero when unspecified.
    }
}

// Describes one submission to [[Gpu.IDevice.submit]].
//
// Slices are borrowed during the call. The lists run in order, after the work of every ticket of
// `waits` is complete; a wait on the same queue is already satisfied by submission order.
// When `timings` is not empty it holds one entry per list, which the device fills with the time it
// spent translating that list, or leaves zero when it does not measure it.
struct SubmitDesc
{
    public
    {
        queue:   QueueKind               = .Graphics     // Queue that runs the lists.
        lists:   [..] const (*const CommandList)         // Lists to run, in order.
        waits:   [..] const SubmitTicket = []            // Work of other queues that must complete first.
        timings: [..] ListTiming         = []            // Translation time of each list, filled by the device when not empty.
        trace:   SubmitTraceContext                      // Optional diagnostics copied at submission.
    }
}

// Optional translation of several submissions at once, before the first of them.
interface ISubmissionEncoding
{
    // Translates the lists of `submissions`, which the caller then submits in the same order with
    // [[Gpu.IDevice.submit]], without any other submission between them.
    //
    // The device translates the lists of all of them in parallel, where each submission alone
    // would translate few. This is a hint: the device may translate nothing, and the submissions
    // report the errors. Waits are ignored. Until the last of them is submitted, the lists stay
    // unchanged and the resources they name stay alive. An empty slice drops what is not submitted.
    mtd encodeAhead(submissions: [..] const SubmitDesc)
}
