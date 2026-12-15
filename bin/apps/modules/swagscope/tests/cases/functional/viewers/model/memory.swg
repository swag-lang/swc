#global private

using Core
using Viewers.Model

// The light options offer the last skies chosen, most recent first, each once.
#test
{
    g_ModelMemory = {}
    defer g_ModelMemory = {}
    for index in 7
    {
        rememberSky(Format.toString("/skies/sky%.hdr", index))
    }

    rememberSky("/skies/sky3.hdr")
    let recent = ref g_ModelMemory.recentSkies
    Swag.require(g_ModelMemory.sky == "/skies/sky3.hdr")
    Swag.require(recent.count == RecentSkyCount)
    Swag.require(recent[0] == "/skies/sky3.hdr" and
                 recent[1] == "/skies/sky6.hdr" and
                 recent[3] == "/skies/sky4.hdr" and
                 recent[4] == "/skies/sky2.hdr")
}
