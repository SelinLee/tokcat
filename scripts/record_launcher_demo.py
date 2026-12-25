#!/usr/bin/env python3
"""Render a white Cyber Wheel GIF and a launcher + menu-bar MP4 offscreen."""
import argparse
from pathlib import Path
import shutil
import subprocess

ROOT = Path(__file__).resolve().parents[1]


def run(*args, cwd=None):
    subprocess.run([str(arg) for arg in args], cwd=cwd, check=True)


def prepare_preview(work):
    """Adapt only the isolated build to a fixed clock and a white backdrop."""
    launcher = work / 'App/Launcher'

    def replace(filename, old, new):
        path = launcher / filename
        source = path.read_text()
        if source.count(old) != 1:
            raise RuntimeError(f'Check the demo adaptation in {filename}: {old!r}')
        path.write_text(source.replace(old, new))

    # Offscreen rendering has no visible panel or display link. Sample the
    # app's animation at the exact video timestamp instead of wall-clock time.
    motion = 'LauncherRadialMotion.swift'
    source = (launcher / motion).read_text()
    start = source.index('        started = ProcessInfo.processInfo.systemUptime')
    end = source.index('\n    }', start)
    replace(motion, source[start:end], '        started = LauncherDemoRecorder.time')
    replace(motion, 'private func advance()', 'func advance()')
    replace(motion, 'ProcessInfo.processInfo.systemUptime - started', 'LauncherDemoRecorder.time - started')
    replace(motion, 'guard animated, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else',
            'guard animated else')
    controller = 'ApplicationLauncherController.swift'
    replace(controller, 'animated: !layoutChanged && !layoutMotion.isActive && panel?.isVisible == true', 'animated: true')
    replace(controller, 'private func recallHistory(', 'func recallHistory(')
    replace(controller, 'let start = Date()', 'let start: Date')
    replace(controller, 'HistoryRoll(previous: query, older: older)',
            'HistoryRoll(previous: query, older: older, start: LauncherDemoRecorder.date)')
    replace(controller, '        if let field = searchField {\n            let selection = next',
            '        radialInputSelection = NSRange(location: query.utf16.count, length: 0)\n'
            '        if let field = searchField {\n            let selection = next')

    # ImageRenderer has no desktop to sample. Use the wheel's own material
    # geometry in white instead of an NSVisualEffectView and hidden text field.
    view = 'LauncherRadialView.swift'
    source = (launcher / view).read_text()
    start = source.index('            if reduceTransparency {')
    end = source.index('\n            }', source.index('LauncherRadialBlur(canvas:', start)) + len('\n            }')
    replace(view, source[start:end], '''            Color.white
                .mask { RadialFogView(canvas: canvas, centerRadius: centerBackdropRadius) }
                .shadow(color: Color(red: 0.02, green: 0.22, blue: 0.25).opacity(0.19), radius: 8, y: 4)''')
    container = 'ApplicationLauncherView.swift'
    source = (launcher / container).read_text()
    start = source.index('        // Keep one native field')
    end = source.index('\n    }', start)
    replace(container, source[start:end], '')
    source = (launcher / view).read_text()
    start = source.index('                let frames = ')
    end = source.index('                    let t = ', start)
    source = source[:start] + '                Group {\n' + source[end:]
    (launcher / view).write_text(source.replace('frame.date.timeIntervalSince(roll.start)',
                                               'LauncherDemoRecorder.date.timeIntervalSince(roll.start)'))

    translations = {'"输入内容…"': '"Type anything…"', '"翻译"': '"Translate"', '"网页搜索"': '"Search"',
                    '"查询中…"': '"Looking up…"', '"松开执行"': '"Release"', '"指向选项"': '"Aim"'}
    for path in launcher.glob('*.swift'):
        source = path.read_text()
        for before, after in translations.items():
            source = source.replace(before, after)
        path.write_text(source)
    for name in ['MenuBarMotionPreview.swift', 'LauncherDemoRecorder.swift']:
        shutil.copy2(ROOT / 'scripts/docs_screenshots' / name, work / 'App' / name)
    # Keep shared views in TokcatApp.swift, with only the demo as entry point.
    app = work / 'App/TokcatApp.swift'
    app.write_text(app.read_text().replace('@main\nstruct TokcatLauncher', 'struct TokcatLauncher'))
    (work / 'App/DemoMain.swift').write_text('''import Foundation
@main
struct Demo {
    @MainActor static func main() throws {
        let directory = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)
        switch CommandLine.arguments[1] {
        case "launcher": try LauncherDemoRecorder.render(to: directory)
        case "menubar": try MenuBarMotionPreview.render(to: directory)
        default: fatalError("Unknown demo")
        }
    }
}
''')


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--work-dir', type=Path, default=Path('/tmp/tokcat-launcher-demo'))
    parser.add_argument('--output', type=Path, default=ROOT / 'docs/assets/demos')
    parser.add_argument('--reuse-launcher', action='store_true', help='Reuse the last light launcher render.')
    args = parser.parse_args()
    work = args.work_dir.resolve()
    if work == ROOT or ROOT in work.parents:
        parser.error('Use a work directory outside the repository.')
    build = work / 'readme-build'
    build.mkdir(parents=True, exist_ok=True)
    shutil.copy2(ROOT / 'Package.swift', build / 'Package.swift')
    for folder in ('App', 'Sources', 'Tests'):
        if (build / folder).exists():
            shutil.rmtree(build / folder)
        shutil.copytree(ROOT / folder, build / folder)
    prepare_preview(build)
    run('swift', 'build', '--product', 'TokcatApp', cwd=build)
    binary = build / '.build/debug/TokcatApp'
    for chapter in ('launcher', 'menubar'):
        frames = work / f'{chapter}-frames'
        if chapter == 'launcher' and args.reuse_launcher:
            if not (frames / 'frame-0356.png').is_file():
                raise RuntimeError('No previous cursor-following launcher render in the work directory.')
            continue
        if frames.exists():
            shutil.rmtree(frames)
        run(binary, chapter, frames)
    export_demo(work / 'launcher-frames', work / 'menubar-frames', args.output)


def export_demo(wheel: Path, status: Path, output: Path):
    output.mkdir(parents=True, exist_ok=True)
    duration = len(list(wheel.glob('frame-*.png'))) / 30
    transition = (
        '[0:v]scale=1200:750:flags=lanczos,format=yuv420p[a];'
        '[1:v]scale=1200:750:flags=lanczos,format=yuv420p[b];'
        f'[a][b]xfade=transition=fade:duration=0.3:offset={duration - 0.3:.6f}[out]')
    run('ffmpeg', '-hide_banner', '-loglevel', 'error', '-y', '-framerate', '30', '-i', wheel / 'frame-%04d.png',
        '-framerate', '30', '-i', status / 'frame-%04d.png', '-filter_complex', transition, '-map', '[out]',
        '-c:v', 'libx264', '-crf', '15', '-pix_fmt', 'yuv420p', '-movflags', '+faststart', '-an', output / 'launcher-chrome.mp4')
    export_loop(wheel, duration, output)
    print(f'Launcher GIF and launcher + menu-bar MP4: {output}')


def export_loop(wheel: Path, duration: float, output: Path):
    # Return to the opening query during the final hold, before the GIF repeats.
    loop = (
        '[0:v]scale=800:500:flags=lanczos,format=gbrp[wheel];'
        '[1:v]scale=800:500:flags=lanczos,format=gbrp[first];'
        f'[wheel][first]xfade=transition=fade:duration=0.25:offset={duration - 0.25:.6f},fps=24,split[a][b];'
        '[a]palettegen=stats_mode=diff[p];[b][p]paletteuse=dither=bayer:bayer_scale=4:diff_mode=rectangle')
    run('ffmpeg', '-hide_banner', '-loglevel', 'error', '-y', '-framerate', '30', '-i', wheel / 'frame-%04d.png',
        '-loop', '1', '-framerate', '30', '-t', '0.3', '-i', wheel / 'frame-0000.png', '-filter_complex', loop,
        '-loop', '0', output / 'launcher-chrome.gif')


if __name__ == '__main__':
    main()
