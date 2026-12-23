#global if #os == Swag.TargetOs.Windows
#global internal
#global namespace Faults

// The handler of Windows goes here. `install` runs before the first compiled program, and `uninstall` after
// the last one, under a lock.
//
// A vectored handler gives the access violations and the divisions by zero to [[resumptionOf]]. When the
// routine is not zero, it writes the three arguments in the registers of the convention, the site in `rax` too,
// the routine in `rip`, and lets the thread go on. Everything else is left to the next handler.
func install() {}
func uninstall() {}
