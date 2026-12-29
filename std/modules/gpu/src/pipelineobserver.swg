#global #[Swag.StrictSafety]
#global public

// The state of pipeline work before a worker takes it.
enum PipelineQueueEvent
{
    Queued
    Dropped
}

// Receives pipeline progress on the thread that makes progress. The receiver lives until work drains.
interface IPipelineObserver
{
    mtd begin(name: string, queued: bool)->u64
    mtd finish(ticket: u64, succeeded: bool)
    mtd queue(event: PipelineQueueEvent)
}
