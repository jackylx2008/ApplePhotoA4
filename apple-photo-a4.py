"""苹果照片转 A4 PDF

用途：
  在 Mac 上构建并打开原生窗口，按拍摄时间选择系统图库照片。
  无需第三方 Python 包或配置文件。首次构建需要 Swift 编译工具。
可选参数：
  --build-only  仅构建应用，不启动、不访问照片。
示例：
  python3 apple-photo-a4.py
输出：
  应用位于项目根目录，PDF 保存位置由用户在窗口中选择，启动日志在 logs/。
"""
from __future__ import annotations

import argparse
import subprocess
import sys
from pathlib import Path

from flows.modules.build_app import build
from logging_config import configure_utf8_stdio, setup_logger


def main() -> int:
    configure_utf8_stdio()
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--build-only", action="store_true", help="只构建应用")
    args = parser.parse_args()
    logger = setup_logger()
    if sys.platform != "darwin":
        logger.error("系统照片图库仅支持 macOS，请在 Mac 上运行。")
        return 1
    try:
        app = build(Path(__file__).resolve().parent)
        logger.info("应用已就绪 %s", app)
        if not args.build_only:
            subprocess.run(["/usr/bin/open", str(app)], check=True)
    except (OSError, subprocess.CalledProcessError) as error:
        logger.error("构建或启动失败，请检查目录权限及 Xcode 命令行工具。%s", error)
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
