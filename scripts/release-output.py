"""Install the three finished files of release.sh, with rollback on failure."""
import os
from contextlib import ExitStack
from pathlib import Path
import shutil
import signal
import stat
import sys
import tempfile


def publish(root, image, archive, replace):
    # Pin both directories for all writes, including rollback. Do not follow
    # a link that replaces a directory after the shell's last check.
    with ExitStack() as stack:
        def folder(name):
            path = root / name
            path.mkdir(exist_ok=True)
            fd = os.open(path, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
            stack.callback(os.close, fd)
            return fd

        dist = folder("dist")
        symbols = folder("symbols")
        if os.path.samestat(os.fstat(dist), os.fstat(symbols)):
            raise OSError("dist and symbols must be separate directories")
        digest = image.with_suffix(".dmg.sha256")
        expected = {image.name, digest.name}
        if set(os.listdir(dist)) - expected:
            raise OSError("unexpected files in dist")

        # Keep old files outside dist until all writes and checks succeed.
        # Hard links preserve metadata and fail safely across filesystems.
        backup = Path(tempfile.mkdtemp(prefix="previous-", dir=root / "build"))
        moves = []
        try:
            for source, fd in ((archive, symbols), (digest, dist), (image, dist)):
                info = source.lstat()
                if not stat.S_ISREG(info.st_mode) or info.st_nlink != 1 or not info.st_size:
                    raise OSError(f"invalid staged file: {source.name}")
                name = source.name
                try:
                    old = os.stat(name, dir_fd=fd, follow_symlinks=False)
                except FileNotFoundError:
                    saved = None
                else:
                    if not replace or not stat.S_ISREG(old.st_mode) or old.st_nlink != 1:
                        raise OSError(f"cannot replace {name}")
                    saved = backup / name
                    os.link(name, saved, src_dir_fd=fd, follow_symlinks=False)
                moves.append((source, fd, info, saved))

            # Each new name is created exclusively, even if it appears
            # after the preflight. Replace existing files by rename only.
            for source, fd, _, saved in moves:
                if saved is None:
                    os.link(source, source.name, dst_dir_fd=fd, follow_symlinks=False)
                    source.unlink()
                else:
                    os.replace(source, source.name, dst_dir_fd=fd)
            if set(os.listdir(dist)) != expected:
                raise OSError("dist changed during installation")
        except BaseException:
            try:
                for source, fd, info, saved in reversed(moves):
                    try:
                        current = os.stat(source.name, dir_fd=fd, follow_symlinks=False)
                    except FileNotFoundError:
                        continue
                    if not os.path.samestat(current, info):
                        continue  # This name was never installed by us.
                    if saved is None:
                        os.unlink(source.name, dir_fd=fd)
                    else:
                        os.replace(saved, source.name, dst_dir_fd=fd)
            except OSError as error:
                raise OSError(f"rollback failed, keep the backups in {backup}: {error}") from error
            shutil.rmtree(backup)
            raise
        shutil.rmtree(backup)


if __name__ == "__main__":
    # Complete or undo this short sequence even on an interrupt.
    signal.pthread_sigmask(signal.SIG_BLOCK, {signal.SIGINT, signal.SIGTERM})
    try:
        publish(Path(sys.argv[1]), Path(sys.argv[2]), Path(sys.argv[3]), sys.argv[4] == "yes")
    except OSError as error:
        sys.exit(f"release: {error}")
