const Slots = 1_s64 << 20

struct Entry
{
    key, value: u64
}

var g_Entries: [Slots] Entry
var g_Used:    s64
var g_State:   u64 = 88172645463325252

func next()->u64
{
    g_State ^= g_State << 13
    g_State ^= g_State >> 7
    g_State ^= g_State << 17
    return g_State
}

func home(key: u64)->s64 => cast(s64, (key * 0x9E3779B97F4A7C15) >> 44)

// Returns the place of `key`, or a free one. Zero is not a key.
func find(key: u64)->s64
{
    var i = home(key)
    while g_Entries[i].key != 0 and g_Entries[i].key != key
    {
        i = (i + 1) & (Slots - 1)
    }

    return i
}

func add(key, value: u64)
{
    let entry = ref g_Entries[find(key)]
    if entry.key == 0
    {
        entry.key   = key
        entry.value = 0
        g_Used      += 1
    }

    entry.value += value
}

func erase(key: u64)->bool
{
    var i = find(key)
    if g_Entries[i].key == 0
    {
        return false
    }

    var hole = i
    while true
    {
        i = (i + 1) & (Slots - 1)
        if g_Entries[i].key == 0
        {
            break
        }

        let start = home(g_Entries[i].key)
        if ((i - start) & (Slots - 1)) >= ((i - hole) & (Slots - 1))
        {
            g_Entries[hole] = g_Entries[i]
            hole = i
        }
    }

    g_Entries[hole].key = 0
    g_Used -= 1
    return true
}

#main
{
    var sum  = 0_u64
    var hits = 0_s64
    var gone = 0_s64
    for i in 12000000_u64
    {
        let r    = next()
        let key  = (r >> 20) % 1000000 + 1
        let what = r & 7
        if what < 3
        {
            add(key, r & 255)
        }
        else if what < 7
        {
            let entry = ref g_Entries[find(key)]
            if entry.key != 0
            {
                hits += 1
                sum  += entry.value * i
            }
        }
        else
        {
            gone += erase(key) ? 1 : 0
        }
    }

    Swag.print(g_Used, " ", hits, " ", gone, " ", sum, "\n")
}
