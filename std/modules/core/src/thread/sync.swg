#global namespace Sync
#global #[Swag.LevelOrder("Log", "Console", "FastPlan", "Plan")]
#global #[Swag.StrictSafety]

// Locks `syncObj` exclusively until the end of the calling scope.
#[Swag.Mixin]
public func scopedLock!{T}(syncObj: *T)
{
    syncObj.lock()
    defer syncObj.unlock()
}

// Locks `syncObj` for shared access until the end of the calling scope.
#[Swag.Mixin]
public func sharedLock!{T}(syncObj: *T)
{
    syncObj.lockShared()
    defer syncObj.unlockShared()
}
