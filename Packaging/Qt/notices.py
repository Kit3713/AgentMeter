"""Stage licenses from the same tagged source as the shared Qt runtime."""
import pathlib
import shutil
import sys
import tarfile
from release_manifest import QT_SOURCE, digest
from swift_notices import swift_notices

# Verify the tagged source before extracting or redistributing any licenses.
archive = pathlib.Path(QT_SOURCE)
digest(archive)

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
