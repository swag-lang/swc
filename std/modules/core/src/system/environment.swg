#global public
#global namespace Env
#global #[Swag.StrictSafety]

// What is known of a desktop request.
enum DesktopLaunchState
{
    Pending       // The launcher is still running, possibly for as long as the application it opened.
    Succeeded     // The request was accepted.
    Failed        // The request could not be started, or its launcher reported that it failed.
}

// A desktop request started by [[Core.Env.launchFile]], whose outcome can arrive later.
//
// Dropping a pending request leaves its launcher running.
struct DesktopLaunch
{
    public readonly state: DesktopLaunchState     // Outcome known at the last poll.

    internal process: Process
}

impl DesktopLaunch
{
    // Returns a request whose outcome is already known.
    internal func settled(state: DesktopLaunchState)->DesktopLaunch
    {
        var result: #returntype
        result.state = state
        return result
    }

    // Looks for the end of the launcher without waiting, and returns the outcome known so far.
    mtd poll()->DesktopLaunchState
        where ends .process
    {
        if .state == .Pending
        {
            let ended = catch .process.tryWaitForExit(Time.Duration.fromMilliseconds(0))
            {
                .state = .Failed
                return .state
            }

            if ended
            {
                .state = .process.exitCode() == 0 ? .Succeeded : .Failed
            }
        }

        return .state
    }
}

// Returns the process command-line arguments.
//
// The returned slice is borrowed from the runtime and remains valid for the
// lifetime of the process. Element zero is the executable path when supplied by
// the operating system.
func arguments()->[..] const string => Swag.args()

// Returns the command-line argument at `index`, or `null` when it is out of range.
func argument(index: u32)->maybe string
{
    let args = Swag.args()
    return index < args.count ? args[index] : null
}

// Returns whether the command line contains `argument` exactly.
func hasArgument(argument: string)->bool => Slice.contains(Swag.args(), argument)

// Returns the executable path reported as command-line argument zero.
//
// Returns an empty string when the runtime did not provide any arguments.
func executablePath()->string
{
    let args = Swag.args()
    return args.count ? args[0] : ""
}

// Returns whether `url` is an absolute web address that [[Env.openUrl]] hands to the system.
//
// Accepted addresses start with `http://`, `https://`, or `mailto:`, in any letter case, and
// contain no space or control character. A `file:` URL, any other scheme, and a relative path are
// refused: the system would resolve them to local files or programs.
func isWebUrl(url: string)->bool
{
    if not Utf8.startsWith(url, "http://", .Latin1NoCase) and
       not Utf8.startsWith(url, "https://", .Latin1NoCase) and
       not Utf8.startsWith(url, "mailto:", .Latin1NoCase)
    {
        return false
    }

    let bytes = cast([..] const u8, url)
    if not Utf8.isValid(bytes)
    {
        return false
    }

    var offset = 0_u64
    while offset < bytes.count
    {
        let {c, eat} = Utf8.decodeRune(bytes[offset to])
        if Unicode.isSpace(c) or Unicode.isControl(c)
        {
            return false
        }

        offset += eat
    }

    return true
}

// Native calls read text up to its terminator, so a zero byte would cut it short.
internal func hasZeroByte(text: string)->bool
    where never locks => Utf8.contains(cast([..] const u8, text), 0_u8)

// Identifies a well-known operating-system directory.
enum SpecialDirectory
{
    Temp               // Temporary files for the current user.
    Font               // Installed system fonts.
    UserAppData        // Roaming application data for the current user.
    UserDocuments      // Documents for the current user.
    CommonAppData      // Application data shared by all users.
    Desktop            // Desktop for the current user.
    Downloads          // Downloads for the current user.
    UserPictures       // Pictures for the current user.
    UserVideos         // Videos for the current user.
    UserMusic          // Music for the current user.
    CommonPictures     // Pictures shared by all users.
    CommonVideos       // Videos shared by all users.
    CommonMusic        // Music shared by all users.
}

// Describes a physical monitor.
#[Swag.Operators(opEquals, opCompare)]
struct Monitor
{
    public
    {
        bounds:           Math.Rectangle     // Logical bounds in desktop coordinates.
        workArea:         Math.Rectangle     // Logical bounds available to applications.
        scaleFactor:      f32 = 1            // Ratio from logical coordinates to physical pixels; one where no monitor is known.
        physicalBounds:   Math.Rectangle     // Physical-pixel bounds in desktop coordinates.
        physicalWorkArea: Math.Rectangle     // Physical-pixel bounds available to applications.
    }
}

// Uses half-open physical monitor bounds to choose the containing monitor or nearest one.
internal func monitorForPointIn(monitors: Array!{Monitor}, point: Math.Point)->Env.Monitor
{
    // First pass: a monitor that contains the point.
    for m in monitors
    {
        if m.physicalBounds.contains(point)
        {
            return m
        }
    }

    // Second pass: the monitor whose rectangle is the closest to the point.
    var result: #returntype
    var bestD2 = Swag.F32.Inf
    for m in monitors
    {
        let r  = m.physicalBounds
        let cx = Math.clamp(point.x, r.x, r.right())
        let cy = Math.clamp(point.y, r.y, r.bottom())
        let dx = point.x - cx
        let dy = point.y - cy
        let d2 = dx * dx + dy * dy
        if d2 < bestD2
        {
            bestD2 = d2
            result = m
        }
    }

    return result
}

// Returns the monitor containing `point`, or the nearest monitor otherwise.
//
// `point` is in physical desktop pixels, the space of window positions and of the
// cursor once the process is DPI aware. Ties between equally near monitors use enumeration order.
func monitorForPoint(point: Math.Point)->Env.Monitor => monitorForPointIn(Env.getMonitors(), point)

// Returns the monitor with the largest intersection with `rectangle`.
//
// `rectangle` is in physical desktop pixels. The first monitor is returned when
// the rectangle does not intersect a monitor, and a default value when there is none.
func monitorForRectangle(rectangle: Math.Rectangle)->Env.Monitor
{
    var result: #returntype
    var bestSurf = 0_f32
    let monitors = Env.getMonitors()
    for m in monitors
    {
        var r1 = rectangle
        r1.intersect(m.physicalBounds)
        let surf = r1.width * r1.height
        if surf > bestSurf
        {
            bestSurf = surf
            result   = m
        }
    }

    if bestSurf == 0 and not monitors.isEmpty()
    {
        result = monitors[0]
    }

    return result
}

// Identifies a virtual-desktop system metric.
enum SystemMetric
{
    DesktopX          // Left edge of the virtual desktop.
    DesktopY          // Top edge of the virtual desktop.
    DesktopWidth      // Width of the virtual desktop.
    DesktopHeight     // Height of the virtual desktop.
}
