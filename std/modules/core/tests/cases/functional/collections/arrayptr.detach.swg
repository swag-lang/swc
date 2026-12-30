#global private

using Swag, CoreTests

#test
{
    g_ApDropCount.store(0)

    scope
    {
        var values: ArrayPtr!{ApTracked}
        values.addNew().id = 1
        values.addNew().id = 2
        let capacity = values.capacity

        values.clear()
        Swag.require(values.isEmpty())
        Swag.require(values.capacity == capacity)
        Swag.require(g_ApDropCount.load() == 2)
    }

    Swag.require(g_ApDropCount.load() == 2)

    scope
    {
        var values: ArrayPtr!{ApTracked}
        let destroyed = values.addNew()
        destroyed.id = 3
        let transferred = values.addNew()
        transferred.id = 4

        values.destroy(destroyed)
        Swag.require(values.count == 2 and g_ApDropCount.load() == 3)

        values.detachAll()
        Swag.require(values.isEmpty() and g_ApDropCount.load() == 3)
        Swag.require(transferred.id == 4)

        values.destroy(transferred)
        Swag.require(g_ApDropCount.load() == 4)
    }

    Swag.require(g_ApDropCount.load() == 4)
}
