#global #[Swag.StrictSafety]
#global if #os == Swag.TargetOs.Linux
#global if #hastag("vault.session.integration")
#global private

using Core

// Uses a private login1 protocol fixture; never locks or suspends the host session.
#[Swag.TestTag("integration.session")]
#test
{
    var monitor: SessionWatch.Monitor
    monitor.start()
    defer monitor.stop()
    Swag.require(monitor.bus != null and monitor.inhibitor >= 0)

    // The fixture answers "idle since ninety seconds ago", read on the same clock as here: the
    // result exceeds ninety seconds by no more than the query itself took.
    let asked   = Time.monotonicMilliseconds()
    var initial = monitor.poll()
    let took    = Time.monotonicMilliseconds() - asked
    Swag.require(not initial.locked and not initial.suspending)
    Swag.require(initial.idleMilliseconds >= 90_000 and initial.idleMilliseconds <= 90_000 + took + 1)
    for state in [1_u32, 2, 0, 3]
    {
        var reply: maybe *void
        let result = monitor.call(monitor.bus,
                                  SessionWatch.LoginService.buffer,
                                  SessionWatch.ManagerPath.buffer,
                                  SessionWatch.ManagerInterface.buffer,
                                  "Advance".buffer,
                                  null,
                                  ref reply,
                                  "u".buffer,
                                  state)
        if reply
        {
            discard monitor.messageUnref(reply)
        }

        Swag.require(result >= 0)
        let current = monitor.poll()
        Swag.require(current.locked == (state == 1 or state == 3) and current.suspending == (state == 2))
        let repeated = monitor.poll()
        Swag.require(not repeated.locked and not repeated.suspending)
        if state == 2
        {
            monitor.finishSuspend()
            Swag.require(monitor.inhibitor == -1)
            reply = null
            let status = monitor.call(monitor.bus,
                                      SessionWatch.LoginService.buffer,
                                      SessionWatch.ManagerPath.buffer,
                                      SessionWatch.ManagerInterface.buffer,
                                      "InhibitorClosed".buffer,
                                      null,
                                      ref reply,
                                      "".buffer)
            Swag.require(status >= 0 and reply != null)
            var closed: s32
            Swag.require(monitor.read(reply, "b".buffer, ref closed) >= 0 and closed != 0)
            discard monitor.messageUnref(reply)
        }

        if state == 0
        {
            Swag.require(monitor.inhibitor >= 0)
        }
    }

    monitor.stop()
    Swag.require(monitor.bus == null and
                 monitor.systemd == null and
                 monitor.display == null and
                 monitor.inhibitor == -1)
}
