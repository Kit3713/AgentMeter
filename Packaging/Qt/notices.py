"""Stage licenses from the same tagged source as the shared Qt runtime."""
import hashlib
import pathlib
import shutil
import sys
import tarfile
from swift_notices import swift_notices

# The v6.8.3 Qt Base source tag and the copy published with AgentMeter
# v0.6.1 match. Verify the archive before reading or redistributing it.
archive = pathlib.Path("qtbase-6.8.3.tar.gz")
digest = hashlib.sha256()
with archive.open("rb") as stream:
    for block in iter(lambda: stream.read(1024 * 1024), b""):
        digest.update(block)
if digest.hexdigest() != "cea5c8f2c20d9cbd684f8a402721e63b87a2886e906f6ec7e0f7e1ff69c83206":
    raise RuntimeError("Review the Qt Base source archive before packaging")

root = pathlib.Path(sys.argv[1])
shutil.copy("LICENSE", root)
shutil.copy("Packaging/Qt/NOTICE.txt", root)
folder = root / "licenses"
folder.mkdir(exist_ok=True)
shutil.copy("Logos/LICENSE",folder / "LobeHub-icons.txt")
with tarfile.open(archive) as source:
    for item in source:
        if not item.isfile():
            continue
        name = pathlib.PurePosixPath(item.name)
        if name.parent.name == "LICENSES" or (
            "3rdparty" in name.parts and name.name.upper().startswith(("LICENSE", "COPYING", "NOTICE", "COPYRIGHT"))
        ):
            target = folder / (name.name if name.parent.name == "LICENSES" else "_".join(name.parts[1:]))
            target.write_bytes(source.extractfile(item).read())
for license_name in ("LGPL-3.0-only.txt","GPL-3.0-only.txt"):
    assert (folder / license_name).stat().st_size > 1000
swift_notices(root)
