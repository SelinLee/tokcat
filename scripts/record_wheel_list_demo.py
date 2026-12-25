#!/usr/bin/env python3
"""Export the README's wheel/list loop from the native launcher preview on macOS."""
import argparse
import shutil
import subprocess
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
DEMO = ROOT / 'scripts/docs_screenshots/WheelListPreview.swift'
# Documentation strings in an isolated build. The application stays in Chinese.
ENGLISH = {
    'LauncherRadialItem.swift': {
        '"翻译"': '"Translate"', '"网页搜索"': '"Search"',
        r'"查看 \(input.text) 的释义"': r'"Look up “\(input.text)”"',
        'detail: engine.displayName': 'detail: engine.displayName == "百度搜索" ? "Baidu" : engine.displayName',
    },
    'ApplicationLauncherView.swift': {
        'Text("轮盘")': 'Text("Wheel")', '"按住 ⌘ 固定"': '"Hold ⌘ to pin"',
        '"↑ ↓ 选择"': '"↑ ↓ Select"', '"   ↩ 执行    esc 收起"': '"   ↩ Run    esc Close"',
    },
}


def run(*args, **kwargs):
    subprocess.run(args, check=True, **kwargs)


def render(build, output, query):
    run('swift', 'build', '--product', 'TokcatApp', cwd=build)
    run(build / '.build/debug/TokcatApp', '--preview-radial-launcher', output,
        '--motion-frames', '--preview-query', query, '--preview-palette', 'original')
    for step, name in [(0, 'wheel'), (32, 'list')]:
        if (output / f'burst-{step:02d}.png').read_bytes() != (output / f'{name}.png').read_bytes():
            raise RuntimeError(f'Unexpected transition at the {name} endpoint')


def localize(build):
    for filename, labels in ENGLISH.items():
        path = build / 'App/Launcher' / filename
        text = path.read_text()
        for original, label in labels.items():
            if original not in text:
                raise ValueError(f'Check the documentation label in {filename} for {original}')
            text = text.replace(original, label)
        path.write_text(text)


def encode(executable, frames, output, name):
    stills = frames / 'loop'
    stills.mkdir(exist_ok=True)
    with subprocess.Popen([executable, frames], stdout=subprocess.PIPE) as feed:
        run('ffmpeg', '-v', 'error', '-y', '-f', 'rawvideo', '-pixel_format', 'bgra',
            '-video_size', '1728x920', '-framerate', '60', '-i', 'pipe:0',
            '-vf', 'scale=1440:-2:flags=lanczos', '-c:v', 'libx264', '-crf', '18',
            '-pix_fmt', 'yuv420p', '-movflags', '+faststart', output / (name + '.mp4'),
            '-vf', 'scale=864:460:flags=lanczos', '-pix_fmt', 'rgb24', stills / '%04d.ppm',
            stdin=feed.stdout)
    if feed.returncode:
        raise RuntimeError(f'Could not render {name}')
    # Match the original 60 Hz samples without rounding the whole loop to 17 ms/frame.
    command = ['img2webp', '-loop', '0', '-min_size', '-lossy', '-q', '86']
    for index, path in enumerate(sorted(stills.glob('*.ppm'))):
        delay = round((index + 1) * 1000 / 60) - round(index * 1000 / 60)
        command.extend(['-d', str(delay), path])
    run(*command, '-o', output / (name + '.webp'))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--output', type=Path, default=ROOT / 'docs/assets/demos')
    output = parser.parse_args().output.resolve()
    output.mkdir(exist_ok=True, parents=True)
    with tempfile.TemporaryDirectory(prefix='tokcat-wheel-list-') as folder:
        work = Path(folder)
        build = work / 'preview'
        build.mkdir()
        shutil.copy2(ROOT / 'Package.swift', build)
        for part in ('App', 'Sources', 'Tests'):
            shutil.copytree(ROOT / part, build / part)
        executable = work / 'compose'
        run('swiftc', '-O', DEMO, '-o', executable)
        render(build, work / 'zh', 'tran 今晚一起看星星')
        encode(executable, work / 'zh', output, 'wheel-list-zh')
        localize(build)
        render(build, work / 'en', 'tran lighthouses')
        encode(executable, work / 'en', output, 'wheel-list-en')


if __name__ == '__main__':
    main()
