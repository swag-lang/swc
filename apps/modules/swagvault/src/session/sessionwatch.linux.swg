#global #[Swag.StrictSafety]
#global if #os == Swag.TargetOs.Linux

using Core

namespace SessionWatch
{
    const LoginService     = "org.freedesktop.login1"
    const ManagerPath      = "/org/freedesktop/login1"
    const ManagerInterface = "org.freedesktop.login1.Manager"
    const SessionInterface = "org.freedesktop.login1.Session"

    struct Snapshot
    {
        locked:           bool
        suspending:       bool
        idleMilliseconds: u64
    }

    // Queried only by the GUI thread. Holding the delay inhibitor gives that thread time to
    // commit and unmount before logind suspends; release it only after handling the notification.
    #[Swag.NoCopy]
    struct Monitor
    {
        systemd:           maybe *void
        bus:               maybe *void
        sessionPath:       String
        inhibitor:         s32 = -1
        lockPending:       bool
        suspendPending:    bool
        wasLocked:         bool
        wasSuspending:     bool
        late process:      Linux.sd_bus_process_fn
        late match:        Linux.sd_bus_add_match_fn
        late enter:        Linux.sd_bus_message_enter_container_fn
        late leave:        Linux.sd_bus_message_exit_container_fn
        late skip:         Linux.sd_bus_message_skip_fn
        late unref:        Linux.sd_bus_unref_fn
        late property:     Linux.sd_bus_get_property_trivial_fn
        late call:         Linux.sd_bus_call_method_fn
        late read:         Linux.sd_bus_message_read_fn
        late messageUnref: Linux.sd_bus_message_unref_fn
        xlib:              maybe *void
        xss:               maybe *void
        display:           maybe *void
        late closeDisplay: Linux.XCloseDisplay_fn
        late rootWindow:   Linux.XDefaultRootWindow_fn
        late queryIdle:    Linux.XScreenSaverQueryInfo_fn
    }

    func symbol!{T}(library: *void, name: string)->T fail
    {
        #[Swag.Trusted("The library gives the address of the function that has this name, and each caller gives the type of its declaration")]
        {
            let address = Linux.dlsym(library, name.buffer)
            if not address
            {
                fail volumeError(.DriverUnavailable)
            }

            return cast(T, address)
        }
    }

    #[Swag.CallingConvention(.C)]
    private func lockSignal(_: *void, data: maybe *void, _: maybe *void)->s32
    {
        #[Swag.Trusted("The bus gives back the monitor that 'openBus' passed, which closes the bus before it ends, and the message that it lends for this call")]
        {
            let monitor = cast(*Monitor, unwrap data)
            monitor.lockPending = true
        }

        return 0
    }

    #[Swag.CallingConvention(.C)]
    private func sleepSignal(message: *void, data: maybe *void, _: maybe *void)->s32
    {
        #[Swag.Trusted("The bus gives back the monitor that 'openBus' passed, which closes the bus before it ends, and the message that it lends for this call")]
        {
            let monitor = cast(*Monitor, unwrap data)
            var preparing: s32
            if monitor.read(message, "b".buffer, ref preparing) >= 0 and preparing != 0
            {
                monitor.suspendPending = true
            }
        }

        return 0
    }

    #[Swag.CallingConvention(.C)]
    private func propertySignal(message: *void, data: maybe *void, _: maybe *void)->s32
    {
        #[Swag.Trusted("The bus gives back the monitor that 'openBus' passed, which closes the bus before it ends, and the message that it lends for this call")]
        {
            let monitor = cast(*Monitor, unwrap data)
            var interfaceName: maybe [*]u8
            if monitor.read(message, "s".buffer, ref interfaceName) < 0 or
               not interfaceName or
               cast(string, cast(cstring, interfaceName)) != SessionInterface
            {
                return 0
            }

            if monitor.enter(message, 'a', "{sv}".buffer) <= 0
            {
                return 0
            }

            while monitor.enter(message, 'e', "sv".buffer) > 0
            {
                var key: maybe [*]u8
                if monitor.read(message, "s".buffer, ref key) < 0 or not key
                {
                    return 0
                }

                if cast(string, cast(cstring, key)) == "LockedHint"
                {
                    if monitor.enter(message, 'v', "b".buffer) <= 0
                    {
                        return 0
                    }

                    var locked: s32
                    if monitor.read(message, "b".buffer, ref locked) >= 0 and locked != 0
                    {
                        monitor.lockPending = true
                    }

                    if monitor.leave(message) < 0
                    {
                        return 0
                    }
                }
                else if monitor.skip(message, "v".buffer) < 0
                {
                    return 0
                }

                if monitor.leave(message) < 0
                {
                    return 0
                }
            }
        }

        return 0
    }

    impl Monitor
    {
        mtd openBus() fail
            where ends .sessionPath
        {
            #[Swag.Trusted("A literal ends with a zero, and the handle is closed by 'closeBus'")]
            {
                .systemd = Linux.dlopen("libsystemd.so.0".buffer, Linux.RTLD_NOW | Linux.RTLD_LOCAL)
            }
            if not .systemd
            {
                fail volumeError(.DriverUnavailable)
            }

            .process      = try symbol!{Linux.sd_bus_process_fn}(.systemd, "sd_bus_process")
            .match        = try symbol!{Linux.sd_bus_add_match_fn}(.systemd, "sd_bus_add_match")
            .enter        = try symbol!{Linux.sd_bus_message_enter_container_fn}(.systemd, "sd_bus_message_enter_container")
            .leave        = try symbol!{Linux.sd_bus_message_exit_container_fn}(.systemd, "sd_bus_message_exit_container")
            .skip         = try symbol!{Linux.sd_bus_message_skip_fn}(.systemd, "sd_bus_message_skip")
            .unref        = try symbol!{Linux.sd_bus_unref_fn}(.systemd, "sd_bus_unref")
            .property     = try symbol!{Linux.sd_bus_get_property_trivial_fn}(.systemd, "sd_bus_get_property_trivial")
            .call         = try symbol!{Linux.sd_bus_call_method_fn}(.systemd, "sd_bus_call_method")
            .read         = try symbol!{Linux.sd_bus_message_read_fn}(.systemd, "sd_bus_message_read")
            .messageUnref = try symbol!{Linux.sd_bus_message_unref_fn}(.systemd, "sd_bus_message_unref")
            let open    = try symbol!{Linux.sd_bus_open_system_fn}(.systemd, "sd_bus_open_system")
            let timeout = try symbol!{Linux.sd_bus_set_method_call_timeout_fn}(.systemd, "sd_bus_set_method_call_timeout")
            let session = try symbol!{Linux.sd_pid_get_session_fn}(.systemd, "sd_pid_get_session")
            let encode  = try symbol!{Linux.sd_bus_path_encode_fn}(.systemd, "sd_bus_path_encode")
            #[Swag.Trusted("The texts end with a zero and are copied by the system, which gives texts that are freed here, and the callbacks get the monitor, which closes the bus before it ends")]
            {
                if open(ref .bus) < 0 or not .bus
                {
                    fail volumeError(.DriverUnavailable)
                }

                if timeout(.bus, 100_000) < 0
                {
                    fail volumeError(.DriverUnavailable)
                }

                var sessionId: maybe [*]u8
                defer if sessionId
                {
                    Linux.free(sessionId)
                }

                var id = Env.variable("XDG_SESSION_ID")
                if session(0, ref sessionId) >= 0 and sessionId
                {
                    id = cast(string, cast(cstring, sessionId))
                }

                if not id.isEmpty()
                {
                    var path: maybe [*]u8
                    defer if path
                    {
                        Linux.free(path)
                    }

                    if encode("/org/freedesktop/login1/session".buffer, unwrap id.buffer, ref path) >= 0 and path
                    {
                        .sessionPath = cast(string, cast(cstring, path))
                    }
                }

                if .match(.bus, null, "type='signal',sender='org.freedesktop.login1',interface='org.freedesktop.login1.Manager',member='PrepareForSleep'".buffer, ref sleepSignal, me) < 0
                {
                    fail volumeError(.DriverUnavailable)
                }

                if not .sessionPath.isEmpty()
                {
                    let lockRule     = Format.toString("type='signal',sender='org.freedesktop.login1',path='%',interface='org.freedesktop.login1.Session',member='Lock'", .sessionPath)
                    let propertyRule = Format.toString("type='signal',sender='org.freedesktop.login1',path='%',interface='org.freedesktop.DBus.Properties',member='PropertiesChanged'", .sessionPath)
                    if .match(.bus, null, unwrap lockRule.buffer, ref lockSignal, me) < 0 or
                       .match(.bus, null, unwrap propertyRule.buffer, ref propertySignal, me) < 0
                    {
                        fail volumeError(.DriverUnavailable)
                    }
                }
            }

            .acquireInhibitor()
        }

        mtd openDisplay() fail
        {
            // X11 has a precise last-input clock. A private connection keeps this observer
            // independent of the GUI renderer's XCB connection and event ownership.
            #[Swag.Trusted("The literals end with a zero, the handles are closed by 'closeDisplayConnection', and the display is the one of the library that opened it")]
            {
                .xlib = Linux.dlopen("libX11.so.6".buffer, Linux.RTLD_NOW | Linux.RTLD_LOCAL)
                if not .xlib
                {
                    fail volumeError(.DriverUnavailable)
                }

                .closeDisplay = try symbol!{Linux.XCloseDisplay_fn}(.xlib, "XCloseDisplay")
                .rootWindow   = try symbol!{Linux.XDefaultRootWindow_fn}(.xlib, "XDefaultRootWindow")
                let open = try symbol!{Linux.XOpenDisplay_fn}(.xlib, "XOpenDisplay")
                .xss = Linux.dlopen("libXss.so.1".buffer, Linux.RTLD_NOW | Linux.RTLD_LOCAL)
                if not .xss
                {
                    fail volumeError(.DriverUnavailable)
                }

                .queryIdle = try symbol!{Linux.XScreenSaverQueryInfo_fn}(.xss, "XScreenSaverQueryInfo")
                .display   = open(null)
                if not .display
                {
                    fail volumeError(.DriverUnavailable)
                }
            }
        }

        mtd start()
            where ends .sessionPath
        {
            .stop()

            // Optional desktop services are independent: a headless or non-systemd session
            // can still supply X11 idle time, and a Wayland session can supply logind hints.
            catch .openBus() { .closeBus() }

            // Xwayland's input clock does not include native Wayland clients. In that session
            // use the compositor's login1 hint rather than inventing inactivity from X11 alone.
            let sessionType    = Env.variable("XDG_SESSION_TYPE")
            let waylandDisplay = Env.variable("WAYLAND_DISPLAY")
            if sessionType == "wayland" or not waylandDisplay.isEmpty()
            {
                return
            }

            catch .openDisplay() { .closeDisplayConnection() }
        }

        mtd acquireInhibitor()
        {
            #[Swag.Trusted("The bus is open, the texts end with a zero, and the reply is read and released before the block ends")]
            {
                if not .bus or .inhibitor >= 0
                {
                    return
                }

                var reply: maybe *void
                defer if reply
                {
                    discard .messageUnref(reply)
                }

                if .call(.bus,
                         LoginService.buffer,
                         ManagerPath.buffer,
                         ManagerInterface.buffer,
                         "Inhibit".buffer,
                         null,
                         ref reply,
                         "ssss".buffer,
                         "sleep".buffer,
                         "Swag Vault".buffer,
                         "Close encrypted volumes before suspend".buffer,
                         "delay".buffer) < 0 or
                   not reply
                {
                    return
                }

                var descriptor: s32 = -1
                if .read(reply, "h".buffer, ref descriptor) >= 0 and descriptor >= 0
                {
                    .inhibitor = Linux.fcntl(descriptor, Linux.F_DUPFD_CLOEXEC, 3_s32)
                }
            }
        }

        mtd finishSuspend()
        {
            #[Swag.Trusted("The descriptor is the duplicate that 'acquireInhibitor' made, closed once")]
            {
                if .inhibitor < 0
                {
                    return
                }

                discard Linux.close(.inhibitor)
                .inhibitor = -1
            }
        }

        mtd readProperty(path: string, interfaceName: string, name: string, kind: u8, output: *void)->bool
        {
            #[Swag.Trusted("The bus is open, a String ends with a zero, and each caller gives the address of the type that the letter names")]
            {
                if not .bus
                {
                    return false
                }

                return .property(.bus, LoginService.buffer, path.buffer, interfaceName.buffer, name.buffer, null, kind, output) >= 0
            }
        }

        mtd poll()->Snapshot
        {
            var result: #returntype
            if .bus
            {
                // Drain queued transitions before polling state. A lock followed by an unlock
                // between timer ticks must still close the protected mounts.
                #[Swag.Trusted("The bus is open, and the signals run on this thread during the call")]
                {
                    for _ in 64 where .process(.bus, null) <= 0
                    {
                        break
                    }
                }

                var preparing: s32
                if .readProperty(ManagerPath, ManagerInterface, "PreparingForSleep", 'b', ref preparing)
                {
                    result.suspending = preparing != 0 and not .wasSuspending
                    .wasSuspending    = preparing != 0
                    if not .wasSuspending
                    {
                        .acquireInhibitor()
                    }
                }

                if not .sessionPath.isEmpty()
                {
                    var locked, idle: s32
                    if .readProperty(.sessionPath, SessionInterface, "LockedHint", 'b', ref locked)
                    {
                        result.locked = locked != 0 and not .wasLocked
                        .wasLocked    = locked != 0
                    }

                    var since: u64
                    if .readProperty(.sessionPath, SessionInterface, "IdleHint", 'b', ref idle) and
                       idle != 0 and
                       .readProperty(.sessionPath, SessionInterface, "IdleSinceHintMonotonic", 't', ref since)
                    {
                        let now = Time.monotonicMilliseconds()
                        if since / 1000 <= now
                        {
                            result.idleMilliseconds = now - since / 1000
                        }
                    }
                }
            }

            if .display
            {
                #[Swag.Trusted("The display is open, and the system writes one structure of the type that the function declares")]
                {
                    var info: Linux.XScreenSaverInfo
                    if .queryIdle(.display, .rootWindow(.display), ref info) != 0
                    {
                        result.idleMilliseconds = info.idle
                    }
                }
            }

            result.locked     = result.locked or .lockPending
            result.suspending = result.suspending or .suspendPending
            .lockPending      = false
            .suspendPending   = false
            return result
        }

        mtd closeBus()
        {
            .finishSuspend()
            #[Swag.Trusted("Each handle is the one that 'openBus' got, released once and then forgotten")]
            {
                if .bus
                {
                    discard .unref(.bus)
                    .bus = null
                }

                if .systemd
                {
                    discard Linux.dlclose(.systemd)
                    .systemd = null
                }
            }

            .sessionPath.clear()
            .lockPending    = false
            .suspendPending = false
            .wasLocked      = false
            .wasSuspending  = false
        }

        mtd closeDisplayConnection()
        {
            #[Swag.Trusted("Each handle is the one that 'openDisplay' got, released once and then forgotten")]
            {
                if .display
                {
                    discard .closeDisplay(.display)
                    .display = null
                }

                if .xss
                {
                    discard Linux.dlclose(.xss)
                    .xss = null
                }

                if .xlib
                {
                    discard Linux.dlclose(.xlib)
                    .xlib = null
                }
            }
        }

        mtd stop() { .closeBus()
            .closeDisplayConnection() }
        mtd opDrop() { .stop() }
    }
}
