"""Measure the contribution of contact shadows with the directional shadow maps active."""
import argparse
import json
from pathlib import Path
import subprocess

from scenes import Scene, courtyard, planter, stairs


FIXTURES = {
    'courtyard': (courtyard, (0, .35, -.15), 2.67, 25, 23, (.52, .66, .55)),
    'stairs': (stairs, (0, .34, -.25), 2.68, -22, 24, (-.58, .62, .53)),
    'planter': (planter, (0, .31, -.12), 2.20, 15, 23, (-.63, .67, .39)),
}

MODES = {
    'maps': ['-contact-shadows', 'false'],
    'fast': ['-contact-shadows', 'true'],
    'adaptive': ['-contact-shadows', 'true', '-contact-view-fraction', '0.4'],
    'refined': ['-contact-shadows', 'true', '-refine-contact-shadows', 'true', '-contact-view-fraction', '0.4'],
}


def capture(args):
    build, target, distance, yaw, pitch, sun = FIXTURES[args.scene]
    root = args.output.resolve() / args.scene
    root.mkdir(exist_ok=True, parents=True)
    asset = root / f'{args.scene}.usda'
    scene = Scene()
    build(scene)
    scene.save(asset)
    profiles = []
    order = args.modes
    for repeat in range(args.repeats):
        order = order if repeat == 0 else list(reversed(order))
        for mode in order:
            frame = root / f'{mode}-{repeat}.pam'
            cmd = [str(args.driver.resolve()), str(asset), str(frame), str(args.width), str(args.height), str(args.frames),
                   '-target', *map(str, target), '-distance', str(distance), '-radius', '4',
                   '-yaw', str(yaw), '-pitch', str(pitch), '-fov', '40', '-samples', str(args.samples),
                   '-sun', *map(str, sun), '2.6', '2.4', '2.14', '-sky', '.17', '.20', '.24',
                   '-screen-space', 'true', '-screen-occlusion', 'false', '-screen-diffuse', 'false',
                   '-screen-reflections', 'false', '-shadows', 'true',
                   '-shadow-atlas-size', str(args.atlas), *MODES[mode]]
            run = subprocess.run(cmd, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
            frame.with_suffix('.log').write_text(run.stdout)
            run.check_returncode()
            profile = next(json.loads(line[8:]) for line in run.stdout.splitlines() if line.startswith('profile '))
            passes = profile['passes']
            if bool(passes.get('contact shadows')) != (mode != 'maps'):
                raise RuntimeError(f'{mode} has unexpected contact-shadow pass status')
            profile['mode'] = mode
            profile['framePath'] = str(frame)
            profiles.append(profile)
            (root / 'profiles.json').write_text(json.dumps(profiles, indent=2) + '\n')
            print(args.scene, repeat, mode, profile['passes'].get('contact shadows'), flush=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('scene', choices=FIXTURES)
    parser.add_argument('--driver', required=True, type=Path)
    parser.add_argument('--output', required=True, type=Path)
    parser.add_argument('--modes', nargs='+', choices=MODES, default=['maps', 'fast', 'adaptive', 'refined'])
    parser.add_argument('--width', type=int, default=576)
    parser.add_argument('--height', type=int, default=384)
    parser.add_argument('--frames', type=int, default=12)
    parser.add_argument('--repeats', type=int, default=1)
    parser.add_argument('--atlas', type=int, default=0, help='shadow atlas side in texels, or 0 for Prism defaults')
    parser.add_argument('--samples', type=int, default=4)
    capture(parser.parse_args())


if __name__ == '__main__':
    main()
