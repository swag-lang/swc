# Mounted eye and eyelid contact

`humanhead.py` mounts the detailed refractive eye in both orbits of the
pinned CC0 MakeHuman head. The existing upper and lower eyelids keep their
original geometry. Their inner and outer margins provide the attachment
rails for 29 upper and 15 lower lashes per eye. The lower tear meniscus
bridges the inner lid and the globe with a narrow concave dielectric ribbon.
Both renderers use the same triangles for the eyes, skin, tapering lashes
and tear surface.

The full head uses 33,432 triangles. With the detailed eyes and existing
lids alone it uses 27,544. The added lashes use 5,280 triangles and the two
menisci 608. The stage exported as a USD crate is 365 KiB. See the [source
and license](organic.md) in the organic benchmark.

## Reproduction

Use the MakeHuman `base.obj` pinned in [`organic.md`](organic.md) and Mitsuba
3.7.1. `humanhead.py` retains the scattering skin of the face fixture. In
the close-up comparison both engines instead use rough, opaque skin so
subsurface sampling does not dominate the eyelid measurement. The rig has
two sphere lights and a constant sky.

```sh
python3 bench/render-benchmark/humanhead.py --source "$bench/MakeHuman-base.obj" \
  --output "$bench/HumanHead.usda"
python3 bench/render-benchmark/face_reference.py --source "$bench/MakeHuman-base.obj" \
  --output "$bench/face-contact" --driver "$bench/out/prismbench" \
  --width 416 --height 320 --spp 768 --samples 4 --mode full --label full
```

Run the comparison again as `--mode planar --label planar` to keep all
geometry and use Prism's prior planar projection without the separate
illumination on the iris. Run `--mode bare --label bare` to keep both
mounted eyes and the original lids and measure the cost of the new lash and
tear geometry against the full variant. The Mitsuba reference uses the
complete assembly in each comparison.

The masks classify the actual visible cornea, its outer band at 78–98% of
the limbal radius, and the first visible surface within 1 mm of either
inner lid rail. Red marks the limbus, green the upper contact, and blue the
lower contact. The separate meniscus mask marks first hits on the wet
surface. The comparison JSON reports display RGB MAE and independent
Mitsuba sample split MAE in those regions for both camera angles.
