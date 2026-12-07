"""Run the production package in a disposable, offline ARM64 Linux guest."""
import argparse
import gzip
from hashlib import sha256
from pathlib import Path, PurePosixPath
import re
import stat
import subprocess
import tarfile
from zipfile import ZipFile

def digest(data):
    return sha256(data).hexdigest()


HERE = Path(__file__).resolve().parent
RELEASE_DIR = "opt/EXPC-RCI-Recovery"
ZIP_SHA = "069a0e9219b2bbecb237e41dfdf81c4edc0254bf31b0cfb98e587b79161815cf"
PREVIOUS_SHA = "ba4feb406b4f00dde78e0ed1787177057321cfee8e6f21c332530b2da53ed467"


def read_tar(entries, archive):
    with tarfile.open(archive, "r:gz", ignore_zeros=True) as source:
        for m in source:
            path = PurePosixPath(m.name)
            if str(path) == "." or path.name.startswith((".SIGN.", ".PKGINFO")):
                continue
            if path.is_absolute() or ".." in path.parts:
                raise ValueError(f"Invalid archive path {path}")
            if m.isdir():
                data, kind = b"", stat.S_IFDIR
            elif m.issym():
                data, kind = m.linkname.encode(), stat.S_IFLNK
            elif m.isfile() or m.islnk():
                data, kind = source.extractfile(m).read(), stat.S_IFREG
            else:
                continue
            entries[path.as_posix()] = (kind | m.mode, m.uid, m.gid, data)


def add_file(entries, path, data, mode):
    for parent in reversed(PurePosixPath(path).parents):
        if str(parent) != ".":
            entries.setdefault(parent.as_posix(), (stat.S_IFDIR | 0o755, 0, 0, b""))
    entries[path] = (stat.S_IFREG | mode, 0, 0, data)


def write_initramfs(args, image):
    rootfs = args.alpine / "alpine-minirootfs-3.23.8-aarch64.tar.gz"
    assert digest(rootfs.read_bytes()) == rootfs.with_suffix(".gz.sha256").read_text().split()[0]
    entries = {}
    for archive in (rootfs, args.alpine / "jq-1.8.2-r0.apk", args.alpine / "oniguruma-6.9.10-r0.apk"):
        read_tar(entries, archive)
    assert digest(args.zip.read_bytes()) == ZIP_SHA
    with ZipFile(args.zip) as archive:
        assert archive.testzip() is None
        package = {name.split("/", 1)[1]: archive.read(name) for name in archive.namelist()}
    for name, data in package.items():
        executable = name.startswith("package/") or name.endswith(".sh")
        add_file(entries, f"{RELEASE_DIR}/{name}", data, 0o700 if executable else 0o600)
    windows_drop = "opt/EXPC-RCI-Recovery/expc-1-0123456789abcdef0123456789abcdef"
    for name, data in package.items():
        if name.startswith("package/") or name == "PACKAGE-SHA256SUMS.txt":
            add_file(entries, f"{windows_drop}/{name}", data, 0o600)
    add_file(entries, "run/windows-backup.sh", f"set -- 'backup' '/{windows_drop}'\n".encode() + package["install-observe.sh"], 0o700)
    if args.previous_zip:
        assert digest(args.previous_zip.read_bytes()) == PREVIOUS_SHA
        with ZipFile(args.previous_zip) as old:
            for name in old.namelist():
                if "/package/" in name:
                    add_file(entries, f"old/package/{PurePosixPath(name).name}", old.read(name), 0o700)
    command = next(line for line in package["TERMIUS_INSTALL_RU.txt"].splitlines() if line.startswith(b"cd /opt/"))
    add_file(entries, "run/termius-command.sh", b"#!/bin/sh\n" + command + b"\n", 0o700)
    if args.ssh_stdin:
        add_file(entries, "run/transport-only", b"", 0o600)
    add_file(entries, "init", (HERE / "arm64-lifecycle.sh").read_text(encoding="utf-8").encode(), 0o700)
    entries["dev/console"] = (stat.S_IFCHR | 0o600, 0, 0, b"")
    entries["dev/null"] = (stat.S_IFCHR | 0o666, 0, 0, b"")

    def write_entry(output, inode, name, mode, uid, gid, body):
        encoded = name.encode() + b"\0"
        major, minor = {"dev/console": (5, 1), "dev/null": (1, 3)}.get(name, (0, 0))
        fields = (inode, mode, uid, gid, 1, 0, len(body), 0, 0, major, minor, len(encoded), 0)
        header = b"070701" + "".join(f"{field:08x}" for field in fields).encode()
        output.write(header + encoded + b"\0" * (-(len(header) + len(encoded)) % 4))
        output.write(body + b"\0" * (-len(body) % 4))

    with gzip.open(image, "wb") as output:
        for number, (name, item) in enumerate(sorted(entries.items()), 1):
            write_entry(output, number, name, *item)
        write_entry(output, 0, "TRAILER!!!", 0, 0, 0, b"")
    return image


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--zip", type=Path, required=True)
    parser.add_argument("--previous-zip", type=Path)
    parser.add_argument("--alpine", type=Path, required=True)
    parser.add_argument("--qemu", type=Path, required=True)
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--ssh-stdin", action="store_true")
    args = parser.parse_args()
    args.output.mkdir(parents=True, exist_ok=False)
    image = write_initramfs(args, args.output / "initramfs.cpio.gz")
    log = args.output / "lifecycle.log"
    command = [str(args.qemu.resolve()), "-M", "virt,gic-version=2", "-cpu", "cortex-a57", "-m", "384", "-smp", "1",
               "-nographic", "-serial", "stdio", "-monitor", "none", "-net", "none", "-no-reboot",
               "-kernel", str((args.alpine / "vmlinuz-virt").resolve()), "-initrd", str(image.resolve()), "-append",
               "console=ttyAMA0 rdinit=/init panic=1 quiet"]
    with log.open("wb") as output:
        result = subprocess.run(command, cwd=args.qemu.resolve().parent, stdin=subprocess.DEVNULL, stdout=output,
                                stderr=subprocess.STDOUT, timeout=690)
    report = log.read_text(encoding="utf-8", errors="replace")
    for line in report.splitlines():
        if line.startswith(("VM PASS", "VM RESULT", "EXPC-RCI [ERROR]")):
            print(line)
    if result.returncode or not re.search(r"(?m)^VM RESULT rc=0 step=complete$", report):
        raise SystemExit(f"ARM64 lifecycle failed, see {log}")


if __name__ == "__main__":
    main()
