"""PDF 字符串识别

用途：
  构建并打开独立的 macOS 窗口，选择 PDF，在 Mac 上识别并按正则提取，按需交给局域网模型复核。
配置：
  PC 复核从项目根目录 .env 和 common.env 读取地址及密钥。本地识别无需配置。
可选参数：
  --build-only  仅编译，不启动窗口。
示例：
  python3 pdf-to-list.py
输出：
  构建 PDFToList.app。识别结果只在窗口展示，不保存到文件。
"""
from __future__ import annotations

import argparse
import platform
import plistlib
import subprocess
import sys
from pathlib import Path
from tempfile import TemporaryDirectory

from flows.modules.build_app import build_icon

MIN_OS = "14.4"


def build_reader(root: Path) -> Path:
    name = "PDFToList"
    bundle_id = "local.applephotoa4.pdftolist"
    app = root / f"{name}.app"
    sources = sorted((root / "flows/recognition/macOS").glob("*.swift"))
    icon = root / "flows/native/Icon.svg"
    target = app / "Contents/MacOS" / name
    if target.is_file() and target.stat().st_mtime >= max(
        path.stat().st_mtime for path in [*sources, icon, Path(__file__)]
    ):
        return app
    with TemporaryDirectory(dir=root, prefix=".build-") as directory:
        bundle = Path(directory) / app.name
        contents = bundle / "Contents"
        (contents / "MacOS").mkdir(parents=True)
        build_icon(icon, Path(directory), contents)
        (contents / "Info.plist").write_bytes(plistlib.dumps({
            "CFBundleIdentifier": bundle_id, "CFBundleExecutable": name,
            "CFBundleName": name, "CFBundleDisplayName": name, "CFBundleIconFile": "Icon.icns",
            "CFBundlePackageType": "APPL", "CFBundleVersion": "1", "CFBundleShortVersionString": "1.0",
            "LSMinimumSystemVersion": MIN_OS, "CFBundleDevelopmentRegion": "zh_CN",
            "CFBundleLocalizations": ["zh_CN"],
            "NSLocalNetworkUsageDescription": "连接你配置的局域网模型，按页识别所选 PDF。",
            "NSAppTransportSecurity": {"NSAllowsLocalNetworking": True},
        }))
        subprocess.run(["xcrun", "swiftc", "-O", "-target", f"{platform.machine()}-apple-macosx{MIN_OS}",
                        *sources, "-o", contents / "MacOS" / name], check=True)
        subprocess.run(["codesign", "--sign", "-", bundle], check=True)
        previous = Path(directory) / "previous.app"
        if app.exists():
            info = plistlib.loads((app / "Contents/Info.plist").read_bytes())
            if info.get("CFBundleIdentifier") != bundle_id:
                raise FileExistsError(f"同名应用已存在 {app}")
            app.rename(previous)
        try:
            bundle.rename(app)
        except OSError:
            if previous.exists():
                previous.rename(app)
            raise
    return app


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--build-only", action="store_true", help="仅编译")
    args = parser.parse_args()
    if sys.platform != "darwin":
        parser.error("此入口需要 macOS 和 Xcode 命令行工具。")
    try:
        app = build_reader(Path(__file__).resolve().parent)
        print(f"应用已就绪 {app}")
        if not args.build_only:
            subprocess.run(["/usr/bin/open", str(app)], check=True)
    except (OSError, subprocess.CalledProcessError) as error:
        parser.error(f"构建或启动失败，请检查目录权限和 Swift 编译工具。{error}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
