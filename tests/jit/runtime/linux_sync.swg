#global if #os == Swag.TargetOs.Linux
#global private

#run
{
    var mutex: Swag.Mutex
    Swag.require(mutex.tryLock())
    Swag.require(not mutex.tryLock())
    mutex.unlock()
    mutex.lock()
    var condition: Swag.Condition
    Swag.require(not condition.waitFor(ref mutex, 0))
    Swag.require(not mutex.tryLock())
    Swag.require(not condition.waitFor(ref mutex, 2))
    Swag.require(not mutex.tryLock())
    mutex.unlock()

    var readers: Swag.RWLock
    Swag.require(readers.tryLockShared())
    Swag.require(readers.tryLockShared())
    Swag.require(not readers.tryLock())
    readers.unlockShared()
    Swag.require(not readers.tryLock())
    readers.unlockShared()
    Swag.require(readers.tryLock())
    Swag.require(not readers.tryLockShared())
    readers.unlock()
}
