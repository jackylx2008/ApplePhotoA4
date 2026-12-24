"""构建独立的 macOS 应用，让系统将照片授权关联到 ApplePhotoA4。"""
import logging
import platform
import plistlib
import subprocess
from pathlib import Path
from tempfile import TemporaryDirectory

NAME = "ApplePhotoA4"
BUNDLE_ID = "local.applephotoa4"
MIN_OS = "14.0"


def build_icon(source: Path, temp: Path, contents: Path) -> None:
    icons = temp / "Icon.iconset"
    icons.mkdir()
    resources = contents / "Resources"
    resources.mkdir()
    for size in (16, 32, 128, 256, 512):
        for scale in (1, 2):
            pixels = str(size * scale)
            suffix = "@2x" if scale == 2 else ""
            dest = icons / f"icon_{size}x{size}{suffix}.png"
            subprocess.run(["sips", "-s", "format", "png", "-z", pixels, pixels, source,
                            "--out", dest], check=True, stdout=subprocess.DEVNULL)
    subprocess.run(["iconutil", "-c", "icns", icons, "-o", resources / "Icon.icns"], check=True)


def build(root: Path) -> Path:
    app = root / f"{NAME}.app"
    sources = sorted((root / "flows").glob("*/*.swift"))
    entitlements = root / "flows/native/Photos.entitlements"
    icon = root / "flows/native/Icon.svg"
    binary = app / "Contents/MacOS" / NAME
    inputs = [*sources, entitlements, icon, Path(__file__)]
    if binary.is_file() and binary.stat().st_mtime >= max(p.stat().st_mtime for p in inputs):
        return app

    logging.info("正在编译 ApplePhotoA4…")
    with TemporaryDirectory(dir=root, prefix=".build-") as temp:
        bundle = Path(temp) / app.name
        contents = bundle / "Contents"
        (contents / "MacOS").mkdir(parents=True)
        build_icon(icon, Path(temp), contents)
        (contents / "Info.plist").write_bytes(plistlib.dumps({
            "CFBundleIdentifier": BUNDLE_ID, "CFBundleExecutable": NAME,
            "CFBundleIconFile": "Icon.icns",
            "CFBundleName": NAME, "CFBundleDisplayName": NAME,
            "CFBundlePackageType": "APPL", "CFBundleVersion": "2",
            "CFBundleShortVersionString": "1.1", "LSMinimumSystemVersion": MIN_OS,
            "CFBundleDevelopmentRegion": "zh_CN", "CFBundleLocalizations": ["zh_CN"],
            "NSHighResolutionCapable": True,
            "NSPhotoLibraryUsageDescription": "按你选择的拍摄时间读取照片，生成本地 A4 PDF。不会修改或删除照片。",
        }))
        subprocess.run([
            "xcrun", "swiftc", "-O", "-target", f"{platform.machine()}-apple-macosx{MIN_OS}",
            *sources, "-o", contents / "MacOS" / NAME,
        ], check=True)
        subprocess.run(["codesign", "--sign", "-", "--entitlements", entitlements, bundle], check=True)
        # 只替换本项目生成的应用，编译失败时旧应用仍可用。
        previous = Path(temp) / "previous.app"
        if app.exists():
            info = plistlib.loads((app / "Contents/Info.plist").read_bytes())
            if info.get("CFBundleIdentifier") != BUNDLE_ID:
                raise FileExistsError(f"存在其他同名应用 {app}")
            app.rename(previous)
        try:
            bundle.rename(app)
        except OSError:
            if previous.exists():
                previous.rename(app)
            raise
    return app
