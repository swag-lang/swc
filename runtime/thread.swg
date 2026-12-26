#global namespace Swag
#global #[Swag.StrictSafety]

// Sets the current thread's diagnostic name and reports whether the host accepted it.
//
// The name must be nonempty and contain no null bytes. On Linux it may hold up to
// 15 bytes. Compile-time execution leaves the compiler's thread name unchanged and returns false.
func setCurrentThreadName(name: string)->bool => not Swag.jit() and __hostSetThreadName(null, name)

// Lets the program say why the calling thread ends it, when the thread uses too much stack or follows a wrong pointer.
//
// The error output receives one line, then the system ends the process as it does without the line. The threads of the
// runtime and of the standard library already call it. Call it first in a thread that comes from the system or from
// another language, then [[Swag.leaveFaultStack]] last. A thread that already has a stack for its signals keeps it.
func enterFaultStack() => __hostEnterFaultStack()

// Gives back what [[Swag.enterFaultStack]] took, at the end of the calling thread.
func leaveFaultStack() => __hostLeaveFaultStack()
