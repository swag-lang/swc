#global namespace Swag

// Sets the current thread's diagnostic name and reports whether the host accepted it.
//
// The name must be nonempty and contain no null bytes. On Linux it may hold up to
// 15 bytes. Compile-time execution leaves the compiler's thread name unchanged and returns false.
func setCurrentThreadName(name: string)->bool => not Swag.jit() and __hostSetThreadName(null, name)
