"""Keep local Swift packages in Xcode's Package Dependencies navigator exactly once."""
import json
from pathlib import Path
import re
import subprocess
import sys
import tempfile

PROJECT = Path(__file__).resolve().parents[1] / 'OhMyShot.xcodeproj/project.pbxproj'


def parse(data):
    return json.loads(subprocess.check_output(['plutil', '-convert', 'json', '-o', '-', '--', '-'], input=data))


def remove_duplicate_folders(data):
    # XcodeGen emits both a package and a folder for a local dependency.
    # Opening the folder first prevents Xcode from loading the package.
    project = parse(data)
    objects = project['objects']
    paths = {item['relativePath'] for item in objects.values() if item['isa'] == 'XCLocalSwiftPackageReference'}
    duplicates = {key for key, item in objects.items()
                  if item['isa'] == 'PBXFileReference' and item.get('lastKnownFileType') == 'folder'
                  and item.get('sourceTree') == 'SOURCE_ROOT' and item.get('path') in paths}
    if not duplicates:
        return data

    for key in duplicates:
        del objects[key]
    for group in objects.values():
        if group['isa'] == 'PBXGroup':
            group['children'] = [child for child in group['children'] if child not in duplicates]

    # Preserve XcodeGen's comments and formatting. Check the resulting object
    # graph before writing, including all package, product and build references.
    lines = data.splitlines(keepends=True)
    pattern = re.compile(rb'^\s*(?:' + b'|'.join(re.escape(key.encode()) for key in duplicates) + rb')\b')
    result = b''.join(line for line in lines if not pattern.match(line))
    if parse(result) != project:
        raise ValueError('Unexpected XcodeGen project format for local packages')
    return result


if __name__ == '__main__':
    project = Path(sys.argv[1]) / 'project.pbxproj' if len(sys.argv) == 2 else PROJECT
    original = project.read_bytes()
    updated = remove_duplicate_folders(original)
    if updated != original:
        with tempfile.TemporaryDirectory(dir=project.parent) as folder:
            temporary = Path(folder) / project.name
            temporary.write_bytes(updated)
            temporary.replace(project)
