"""Generate three small, original USDA contact-shadow fixtures."""
import argparse
import math
from pathlib import Path
import random
import sys

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from organic import tuple_text, usd_material


class Scene:
    def __init__(self):
        self.materials = {}
        self.geometry = {}

    def material(self, name, color, roughness):
        self.materials[name] = usd_material(name, color, roughness)
        return name

    def mesh(self, material, points, faces):
        vertices, polygons = self.geometry.setdefault(material, ([], []))
        offset = len(vertices)
        vertices.extend(points)
        polygons.extend(tuple(offset + i for i in face) for face in faces)

    def box(self, material, center, size):
        x, y, z = center
        a, b, c = (edge / 2 for edge in size)
        points = [(x-a,y-b,z-c), (x+a,y-b,z-c), (x+a,y-b,z+c), (x-a,y-b,z+c),
                  (x-a,y+b,z-c), (x+a,y+b,z-c), (x+a,y+b,z+c), (x-a,y+b,z+c)]
        self.mesh(material, points, [(0,1,2,3), (4,7,6,5), (0,4,5,1), (2,6,7,3), (0,3,7,4), (1,5,6,2)])

    def pot(self, material, soil, x, z, height, radius):
        sides = 18
        rings = [(0.01, .74), (height*.10, .78), (height*.87, .97), (height*.89, 1.0), (height, 1.0), (height, .87), (height*.90, .85)]
        points = [(x+r*radius*math.cos(2*math.pi*i/sides), y, z+r*radius*math.sin(2*math.pi*i/sides))
                  for y, r in rings for i in range(sides)]
        faces = [(j*sides+i, (j+1)*sides+i, (j+1)*sides+(i+1)%sides, j*sides+(i+1)%sides)
                 for j in range(len(rings)-1) for i in range(sides)]
        self.mesh(material, points, faces)
        bottom = len(points)-sides
        self.mesh(soil, points[bottom:], [tuple(reversed(range(sides)))])

    def save(self, path):
        blocks = ['#usda 1.0\n(metersPerUnit = 1\n upAxis = "Y")', *self.materials.values()]
        for material, (points, faces) in self.geometry.items():
            vertices = ", ".join(tuple_text(point) for point in points)
            counts = ", ".join(str(len(v)) for v in faces)
            indices = ", ".join(str(i) for v in faces for i in v)
            blocks.append(f'''def Mesh "{material}Geometry" (prepend apiSchemas = ["MaterialBindingAPI"]) {{
    uniform token subdivisionScheme = "none"
    uniform bool doubleSided = true
    point3f[] points = [{vertices}]
    int[] faceVertexCounts = [{counts}]
    int[] faceVertexIndices = [{indices}]
    rel material:binding = </{material}>
}}''')
        path.write_text("\n\n".join(blocks) + "\n", encoding="ascii")


def tile_floor(scene, cols=8, rows=7, step=.48):
    sand = scene.material('Grout', (.29,.25,.19), .95)
    colors = [(.43,.39,.33), (.51,.46,.39), (.38,.37,.34), (.47,.43,.38)]
    tiles = [scene.material(f'Paver{i}', color, .86) for i, color in enumerate(colors)]
    scene.box(sand, (0,-.076,0), (cols*step,.1,rows*step))
    for j in range(rows):
        for i in range(cols):
            x = (i - (cols-1)/2) * step
            z = (j - (rows-1)/2) * step
            scene.box(tiles[(i*7+j*j)%len(tiles)], (x,-.024,z), (step-.010,.048,step-.010))


def courtyard(scene):
    tile_floor(scene)
    metal = scene.material('Iron', (.077,.095,.105), .35)
    oiled = scene.material('Oak', (.48,.23,.093), .55)
    ends = scene.material('OakEdge', (.34,.14,.054), .62)
    brass = scene.material('Fastener', (.38,.25,.105), .3)
    wall = scene.material('Plaster', (.63,.49,.35), .88)
    scene.box(wall, (0,.55,-1.34), (3.4,1.10,.20))
    for x in (-.68,.68):
        for z in (-.19,.18):
            scene.box(metal, (x,.226,z), (.044,.452,.037))
            scene.box(metal, (x,.011,z), (.074,.022,.065))
        scene.box(metal, (x,.422,0), (.05,.04,.47))
        scene.box(metal, (x,.663,-.183), (.037,.45,.04))
    for i in range(6):
        z = -.204 + i*.078
        scene.box(oiled if i%3 else ends, (0,.465,z), (1.60,.044,.070))
        for x in (-.68,.68):
            scene.box(brass, (x,.488,z), (.016,.002,.013))
    for i in range(4):
        scene.box(oiled if i%3 else ends, (0,.567+i*.082,-.203), (1.60,.064,.043))
    for j in range(3):
        scene.box(ends, (.72+j*.072,.016+j*.006,.55-j*.033), (.054,.032+j*.012,.076))


def stairs(scene):
    tile_floor(scene)
    riser = scene.material('Stone', (.42,.36,.28), .9)
    edge = scene.material('Tread', (.63,.57,.45), .79)
    rail = scene.material('Rail', (.095,.115,.119), .31)
    for i in range(5):
        h = i*.136+.105
        z = .31-i*.258
        scene.box(riser, (0,h/2,z-.133), (1.94,h,.266))
        for j in range(6):
            scene.box(edge, ((j-2.5)*.319,h+.013,z-.136), (.316,.026,.29))
        for x in (-1.005,1.005):
            scene.box(riser, (x,h/2,z-.137), (.067,h,.263))
        for x in (-.82,.82):
            if i%2==0:
                scene.box(rail, (x,h+.235,z-.1), (.021,.45,.023))
                scene.box(rail, (x,h+.034,z-.1), (.068,.016,.063))
            scene.box(rail, (x,h+.464,z-.13), (.043,.028,.245))
    scene.box(riser, (0,.326,-1.115), (2.095,.691,.29))


def leaves(scene, rng, x, y, z, span, materials):
    for i in range(32):
        angle=i*2.39996323
        dx,dz=math.cos(angle),math.sin(angle)
        reach=span*rng.uniform(.44,1)
        tip=rng.uniform(.02,.38)*span
        width=span*rng.uniform(.10,.18)
        points=[]
        for j in range(7):
            t=j/6
            center=(x+dx*reach*t,y+reach*.57*math.sin(t*math.pi*.88)+tip*t,z+dz*reach*t)
            spread=width*(.03+.97*math.sin(math.pi*t))
            points.extend([(center[0]+s*dz*spread,center[1]-.28*abs(s)*spread,center[2]-s*dx*spread)
                           for s in (-1,0,1)])
        polys=[(j*3+k,(j+1)*3+k,(j+1)*3+k+1,j*3+k+1) for j in range(6) for k in range(2)]
        scene.mesh(materials[i%len(materials)],points,polys)


def planter(scene):
    tile_floor(scene)
    terra = scene.material('Terracotta', (.50,.22,.115), .63)
    glaze = scene.material('Glaze', (.14,.32,.28), .46)
    soil = scene.material('Soil', (.102,.065,.035), .94)
    green = [scene.material('PlantDark', (.102,.27,.078), .57),
             scene.material('PlantLight', (.245,.42,.092), .61),
             scene.material('PlantOlive', (.23,.34,.11), .66)]
    rng=random.Random(606)
    for material,x,z,h,r,spread in [(terra,-.38,-.16,.405,.256,.52),(glaze,.36,.26,.268,.185,.38),(terra,.37,-.58,.332,.207,.44)]:
        scene.pot(material,soil,x,z,h,r)
        leaves(scene,rng,x,h*.91,z,spread,green)
    for j in range(6):
        scene.box(terra, (.44+j*.037,.011+j*.002,.54+j*.014), (.035,.022+j*.004,.032))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("output", type=Path)
    args = parser.parse_args()
    args.output.mkdir(parents=True, exist_ok=True)
    for name, build in [('courtyard',courtyard), ('stairs',stairs), ('planter',planter)]:
        scene = Scene()
        build(scene)
        scene.save(args.output / f'{name}.usda')


if __name__ == '__main__':
    main()
