#global #[Swag.StrictSafety]
#global public

using Core, Core.Math

// The shape of a [[Prism.FogVolume]] in its own space.
enum FogVolumeShape
{
    Box        // The cube from -1 to 1 along each axis.
    Sphere     // The ball of radius 1 around the origin.
}

// A region of extra density in the volumetric fog of a [[Prism.RenderWorld]], such as mist over a
// pond or smoke in a room.
//
// Its shape is placed by a transform, whose scale sets its size. Its density adds to the height
// profile of [[Prism.VolumetricFogSettings]], with the same albedo, phase, noise and lighting;
// it fades to zero over `edge` of the way from the center to the surface. The fog's own settings
// decide whether it shows: a volume adds nothing while the fog is off. [[Prism.RenderWorld.clear]]
// and [[Prism.RenderWorld.extract]] forget the volumes of a world, as they forget its lights.
// Edits refresh the extinction history around the old and new positions in each view.
struct FogVolume
{
    public
    {
        shape:   FogVolumeShape = .Box     // Shape of the region.
        density: f32 = 0.1     // Extinction per world unit added at the center, as the fog's density.
        edge:    f32 = 0.5     // Share of the way from the surface to the center over which the density fades in, from 0 to 1.
    }
}

// Names a fog volume of a [[Prism.RenderWorld]]; the zero value names nothing.
//
// A handle stays valid until its volume is removed. The slot is then reused by a later volume
// under another generation, so the old handle never names the new volume.
struct FogVolumeHandle
{
    public
    {
        slot:       u32     // Index of the volume in the world's volume array.
        generation: u32     // Use count of the slot, zero for no volume.
    }
}

impl FogVolumeHandle
{
    // Reports whether the handle names a volume, live or removed since.
    mtd const isValid()->bool => .generation != 0
}

// Most fog volumes the fog reads in one frame: the nearest ones that reach the fog's volume.
const MaxFogVolumes = 32_u32

// One fog volume in world space, as the fog reads it.
internal struct RenderFogVolume
{
    volume:  FogVolume
    toLocal: Matrix4x4     // World space to the space of its shape.
    center:  Vector3       // World position of its origin.
    radius:  f32           // Radius of a sphere around `center` that holds it.
    live:    bool
}

internal impl RenderFogVolume
{
    // Places the volume with the transform `transform` from its space to world space.
    mtd place(transform: Matrix4x4)
    {
        .toLocal = transform.inverted()
        .center  = transform.transformPoint({0, 0, 0})
        let x = transform.transformDirection({1, 0, 0}).length()
        let y = transform.transformDirection({0, 1, 0}).length()
        let z = transform.transformDirection({0, 0, 1}).length()
        .radius = .volume.shape == .Box ? Math.sqrt(x * x + y * y + z * z) : Math.max(x, Math.max(y, z))
    }
}

// The fog volumes of a [[Prism.RenderWorld]], one slot per volume, with stable handles.
internal struct WorldFogVolumes
{
    records:     Array!{RenderFogVolume}
    generations: Array!{u32}
    freeSlots:   Array!{u32}
    liveCount:   u64
}

internal impl WorldFogVolumes
{
    mtd const contains(volume: FogVolumeHandle)->bool
    {
        return volume.isValid() and
               volume.slot < .generations.count and
               .generations[volume.slot] == volume.generation and
               .records[volume.slot].live
    }
}

impl RenderWorld
{
    // Adds the fog volume `volume`, placed by the transform `transform` from its space to world
    // space, and returns its handle.
    mtd addFogVolume(volume: FogVolume, transform: Matrix4x4)->FogVolumeHandle
        where ends .fogVolumes.generations
        where ends .fogVolumes.records
        where ends .fogVolumes.freeSlots
    {
        .ensureLifetime()
        var slot: u32
        if .fogVolumes.freeSlots.isEmpty()
        {
            slot = cast(u32, .fogVolumes.records.count)
            .fogVolumes.records.add({})
            .fogVolumes.generations.add(0)
        }
        else
        {
            slot = .fogVolumes.freeSlots.popBack()
        }

        let record = ref .fogVolumes.records[slot]
        record.volume = volume
        record.live   = true
        record.place(transform)
        .fogVolumes.generations[slot] += 1
        .fogVolumes.liveCount         += 1
        .noteFogChange()
        return {slot, .fogVolumes.generations[slot]}
    }

    // Moves the live fog volume `volume` to the transform `transform`.
    mtd setFogVolumeTransform(volume: FogVolumeHandle, transform: Matrix4x4)
    {
        Swag.assert(.fogVolumes.contains(volume), "the fog volume was removed")
        .fogVolumes.records[volume.slot].place(transform)
        .noteFogChange()
    }

    // Replaces the shape, density and edge of the live fog volume `volume` with those of `value`,
    // where it stands.
    mtd setFogVolume(volume: FogVolumeHandle, value: FogVolume)
    {
        Swag.assert(.fogVolumes.contains(volume), "the fog volume was removed")
        let record  = ref .fogVolumes.records[volume.slot]
        let toWorld = record.toLocal.inverted()
        record.volume = value
        record.place(toWorld)
        .noteFogChange()
    }

    // Removes the fog volume `volume`; its handle no longer names anything.
    mtd removeFogVolume(volume: FogVolumeHandle)
        where ends .fogVolumes.freeSlots
    {
        Swag.assert(.fogVolumes.contains(volume), "the fog volume was removed")
        .fogVolumes.records[volume.slot].live = false
        .fogVolumes.freeSlots.add(volume.slot)
        .fogVolumes.liveCount -= 1
        .noteFogChange()
    }

    // Reports whether `volume` names a live fog volume of this world.
    mtd const containsFogVolume(volume: FogVolumeHandle)->bool => .fogVolumes.contains(volume)

    // Returns the number of live fog volumes.
    mtd const fogVolumeCount()->u64 => .fogVolumes.liveCount
}
