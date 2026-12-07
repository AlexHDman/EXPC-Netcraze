"""Verify the 1.5 RC archive and the checked-in production payload."""
import argparse
import hashlib
from pathlib import Path, PurePosixPath
import stat
import subprocess
import tempfile
from zipfile import ZipFile


VERSION = "EXPC-RCI-Recovery-1.5-RC"
ARCHIVE_SHA = "069a0e9219b2bbecb237e41dfdf81c4edc0254bf31b0cfb98e587b79161815cf"
PACKAGE = {
    "package/S04expc-rci", "package/S05zexpc-rci-post", "package/backup.sh",
    "package/bounded-run.sh", "package/check.sh", "package/install.sh",
    "package/manager.sh", "package/rci-recovery.sh", "package/rollback.sh",
    "package/uninstall.sh",
}
RUNTIME = PACKAGE | {
    "debug-check.sh", "install-observe.sh", "EXPC-RCI-Recovery.bat", "Launcher.ps1",
    "Transport.psm1", "PACKAGE-SHA256SUMS.txt", "RELEASE-SHA256.txt", "VERSION",
    "TERMIUS_INSTALL_RU.txt",
}
ALL = RUNTIME | {
    "CHANGELOG.md", "COMPATIBILITY.md", "QUICK_START_RU.txt", "README_RU.md",
    "SHA256SUMS.txt", "TEST_RESULTS.md",
}


def require(condition, name):
    if not condition:
        raise SystemExit(f"Verification failed: {name}")


def digest(data):
    return hashlib.sha256(data).hexdigest()


def manifest(files):
    return "".join(f"{digest(data)}  {name}\n" for name, data in sorted(files.items())).encode()


def load_archive(path):
    require(digest(path.read_bytes()) == ARCHIVE_SHA, "ZIP SHA-256")
    with ZipFile(path) as archive:
        require(archive.testzip() is None, "ZIP CRC")
        files = {}
        for member in archive.infolist():
            entry = PurePosixPath(member.filename)
            require(len(entry.parts) >= 2 and entry.parts[0] == VERSION, "ZIP root")
            name = PurePosixPath(*entry.parts[1:]).as_posix()
            kind = stat.S_IFMT(member.external_attr >> 16)
            require(name in ALL and name not in files and kind == stat.S_IFREG, "ZIP allowlist/type")
            files[name] = archive.read(member)
    require(set(files) == ALL, "ZIP completeness")
    require(files["SHA256SUMS.txt"] == manifest({k: v for k, v in files.items() if k != "SHA256SUMS.txt"}),
            "full manifest")
    require(files["PACKAGE-SHA256SUMS.txt"] == manifest({k: files[k] for k in PACKAGE}), "package manifest")
    pins = [digest(files[k]) for k in ("PACKAGE-SHA256SUMS.txt", "debug-check.sh", "install-observe.sh")]
    require(files["RELEASE-SHA256.txt"].decode().splitlines() == pins, "release pins")
    return files


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("zip", type=Path)
    parser.add_argument("--busybox")
    parser.add_argument("--shellcheck")
    parser.add_argument("--sidecar", type=Path)
    args = parser.parse_args()
    files = load_archive(args.zip)
    if args.sidecar:
        require(args.sidecar.read_text(encoding="ascii").split() == [ARCHIVE_SHA, f"{VERSION}.zip"], "external sidecar")
    product = Path(__file__).resolve().parents[1]
    src = product / "src"
    require({p.relative_to(src).as_posix() for p in src.rglob("*") if p.is_file()} == RUNTIME,
            "runtime allowlist")
    for name in RUNTIME:
        require((src / name).read_bytes() == files[name], f"source bytes: {name}")
    line = next(line for line in files["TERMIUS_INSTALL_RU.txt"].decode().splitlines() if line.startswith("cd /opt/"))
    require(digest(files["install-observe.sh"]) in line, "Termius pin")
    for name in ("README.md", "README_EN.md"):
        doc = (product / name).read_text(encoding="utf-8")
        require(line in doc.splitlines(), f"Termius command: {name}")
    with tempfile.TemporaryDirectory(prefix="expc-verification-") as temp:
        for name in sorted(PACKAGE | {"debug-check.sh", "install-observe.sh"}):
            data = files[name]
            require(data.startswith(b"#!/bin/sh\n") and b"\r" not in data, f"shell LF: {name}")
            shell = Path(temp) / name
            shell.parent.mkdir(parents=True, exist_ok=True)
            shell.write_bytes(data)
            if args.busybox:
                subprocess.run([args.busybox, "sh", "-n", str(shell)], check=True)
            if args.shellcheck:
                subprocess.run([args.shellcheck, "--shell=sh", str(shell)], check=True)
        if args.busybox:
            fixture = Path(__file__).with_name("arm64-lifecycle.sh")
            subprocess.run([args.busybox, "sh", "-n", str(fixture)], check=True)
    print(f"PASS: {len(files)} ZIP files, {len(files)-1} manifest hashes, {len(RUNTIME)} exact source files")


if __name__ == "__main__":
    main()
