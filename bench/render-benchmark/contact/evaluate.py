"""Score screen-space darkening against geometric visibility and compose A/B crops."""
import argparse
import json
from pathlib import Path
from statistics import median

import drjit as dr
import mitsuba as mi
import numpy as np
from PIL import Image, ImageDraw, ImageFont

from capture import FIXTURES
from scenes import Scene
from benchimage import read_netpbm, write_png


def visibility(fixture, width, height):
    build, target, distance, yaw, pitch, sun = fixture
    source = Scene()
    build(source)
    meshes = {'type': 'scene'}
    for material, (points, faces) in source.geometry.items():
        triangles = [(face[0], face[j], face[j+1]) for face in faces for j in range(1,len(face)-1)]
        mesh = mi.Mesh(material, len(points), len(triangles))
        params = mi.traverse(mesh)
        params['vertex_positions'] = np.asarray(points, dtype=np.float32).ravel()
        params['faces'] = np.asarray(triangles, dtype=np.uint32).ravel()
        params.update()
        meshes[material] = mesh
    scene = mi.load_dict(meshes)

    yaw, pitch = np.deg2rad([yaw, pitch])
    right = np.array([np.cos(yaw), 0, -np.sin(yaw)])
    back = np.array([np.cos(pitch)*np.sin(yaw), np.sin(pitch), np.cos(pitch)*np.cos(yaw)])
    up = np.cross(back,right)
    eye = mi.Point3f(*(target+distance*back).tolist())
    sun = mi.Vector3f(*(np.asarray(sun)/np.linalg.norm(sun)).tolist())
    tan = np.tan(np.deg2rad(20))
    x, y = np.meshgrid(np.arange(width),np.arange(height))
    shadowed = np.ones((height,width), dtype=bool)
    lit = shadowed.copy()
    for u,v in ((.375,.125),(.875,.375),(.125,.625),(.625,.875)):
        dx = (2*(x+u)-width)*tan/height
        dy = (height-2*(y+v))*tan/height
        direction = dx[...,None]*right + dy[...,None]*up - back
        ray = mi.Ray3f(eye, dr.normalize(mi.Vector3f(*direction.reshape(-1,3).T.astype(np.float32))))
        hit = scene.ray_intersect(ray)
        normal = dr.select(dr.dot(hit.n,-ray.d) >= 0, hit.n, -hit.n)
        faces_light = hit.is_valid() & (dr.dot(normal,sun) > 1e-4)
        occluded = scene.ray_test(hit.spawn_ray(sun), active=faces_light)
        shadowed &= np.asarray(faces_light & occluded).reshape(height,width)
        lit &= np.asarray(faces_light & ~occluded).reshape(height,width)
    return shadowed, lit


def scene_metrics(folder, fixture):
    runs = json.loads((folder/'profiles.json').read_text())
    images = {}
    for run in runs:
        mode = run['mode']
        if mode not in images:
            images[mode] = read_netpbm(folder/Path(run['framePath']).name)[:,:,:3]
    height,width,_ = images['maps'].shape
    shadow, lit = visibility(fixture,width,height)
    write_png(folder/'visibility.png', np.stack((lit,shadow, np.zeros_like(lit)),axis=-1))
    layers, metrics = {}, {}
    for mode,img in images.items():
        if mode == 'maps':
            continue
        change = np.rint((images['maps']-img)*255).max(axis=-1)
        detected = change >= 8
        layers[mode] = detected
        ms = [r['passes']['contact shadows']['median'] for r in runs if r['mode']==mode]
        metrics[mode] = {'confirmed':int((detected & shadow).sum()), 'outside':int((detected & lit).sum()),
                         'edges_or_unlit':int((detected & ~(shadow|lit)).sum()), 'darkened':int(detected.sum()),
                         'contact_ms':median(ms), 'pass_medians_ms':ms}
    return images, layers, shadow, lit, metrics


def best_crop(mask, width, height):
    a = np.pad(mask, ((1,0),(1,0))).cumsum(0).cumsum(1)
    score = a[height:,width:] - a[height:,:-width] - a[:-height,width:] + a[:-height,:-width]
    y,x = np.unravel_index(score.argmax(),score.shape)
    return (x,y,x+width,y+height)


def to_image(rgb):
    return Image.fromarray(np.rint(rgb*255).astype('uint8'))


def montage(root, frames):
    width,height=252,164
    margin, header = 10, 30
    canvas=Image.new('RGB',(4*width+2*margin,len(frames)*(height+header)+2*margin+24),'#19212b')
    draw=ImageDraw.Draw(canvas)
    font=ImageFont.truetype('/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf',14)
    labels={'courtyard':'Banc', 'stairs':'Marches', 'planter':'Jardinières'}
    for index,(name,(images,masks,shadow,lit,_)) in enumerate(frames.items()):
        selected = masks['fast'] | masks['refined']
        region=best_crop(selected,width,height)
        overlay=np.clip(images['maps']*.38,0,1)
        overlay[masks['fast'] & shadow]=(.44,.84,.59)
        overlay[masks['fast'] & lit]=(.87,.41,.30)
        overlay[masks['fast'] & ~(shadow|lit)]=(.83,.71,.37)
        y=margin+index*(height+header)
        for column,(label,im) in enumerate(((f'{labels[name]} · shadow maps',images['maps']),
                         ('+ Contact rapide',images['fast']),('+ Contact raffiné',images['refined']),
                         ('Apport du mode rapide',overlay))):
            x=margin+column*width
            canvas.paste(to_image(im).crop(region),(x,y+header))
            draw.text((x+7,y+6),label,font=font,fill='#eef2f7')
    draw.text((margin+7, len(frames)*(height+header)+margin+3),
              "Vert · ombre confirmée par le rayon     Orange · surface éclairée     Jaune · bord ou surface non classée",
              font=font,fill='#eef2f7')
    canvas.save(root/'contacts-gros-plans.png')

    thumb_width=360
    thumb_height=int(thumb_width*next(iter(frames.values()))[0]['maps'].shape[0]/next(iter(frames.values()))[0]['maps'].shape[1])
    overview=Image.new('RGB',(3*thumb_width+2*margin,len(frames)*(thumb_height+header)+2*margin),'#19212b')
    draw=ImageDraw.Draw(overview)
    for row,(name,(images,*_)) in enumerate(frames.items()):
        for column,(label,key) in enumerate(((f'{labels[name]} · shadow maps','maps'),('+ Contact rapide','fast'),('+ Contact raffiné','refined'))):
            x,y=margin+column*thumb_width,margin+row*(thumb_height+header)
            overview.paste(to_image(images[key]).resize((thumb_width,thumb_height),Image.Resampling.LANCZOS),(x,y+header))
            draw.text((x+7,y+6),label,font=font,fill='#eef2f7')
    overview.save(root/'contacts-scenes.png')


def main():
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('captures',type=Path)
    parser.add_argument('--scenes', nargs='+', choices=FIXTURES, default=list(FIXTURES))
    args=parser.parse_args()
    mi.set_variant('llvm_ad_rgb')
    fixtures={name:scene_metrics(args.captures/name,FIXTURES[name]) for name in args.scenes}
    montage(args.captures,fixtures)
    (args.captures/'comparison.json').write_text(json.dumps({name: data[-1] for name,data in fixtures.items()},indent=2)+'\n')


if __name__ == '__main__':
    main()
