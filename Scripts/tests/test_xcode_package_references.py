"""Check the package graph the Xcode UI will open, including a real generated project."""
import importlib.util
from pathlib import Path
import sys
import unittest

spec = importlib.util.spec_from_file_location(
    'package_references', Path(__file__).resolve().parents[1] / 'xcode-package-references.py')
project = importlib.util.module_from_spec(spec)
spec.loader.exec_module(project)


@unittest.skipUnless(sys.platform == 'darwin', 'Uses the macOS project parser')
class ProjectTests(unittest.TestCase):
    def test_remove_only_matching_source_root_folders_and_preserve_package_linkage(self):
        data = b'''
{
    objects = {
        AA /* Local */ = {isa = XCLocalSwiftPackageReference; relativePath = "Source With Spaces/Kit"; };
        BB /* Kit */ = {isa = PBXFileReference; lastKnownFileType = folder; path = "Source With Spaces/Kit"; sourceTree = SOURCE_ROOT; };
        CC /* Kit Other */ = {isa = PBXFileReference; lastKnownFileType = folder; path = "Other/Kit"; sourceTree = SOURCE_ROOT; };
        DD /* Kit Product */ = {isa = XCSwiftPackageProductDependency; productName = Kit; };
        EE /* Group */ = {
            isa = PBXGroup;
            children = (
                BB /* Kit */,
                CC /* Kit Other */,
            );
        };
    };
}
'''
        updated = project.remove_duplicate_folders(data)
        before = project.parse(data)['objects']
        after = project.parse(updated)['objects']
        self.assertEqual(after.keys(), {'AA', 'CC', 'DD', 'EE'})
        for key in ['AA', 'CC', 'DD']:
            self.assertEqual(after[key], before[key])
        self.assertEqual(after['EE']['children'], ['CC'])
        self.assertEqual(project.remove_duplicate_folders(updated), updated)

    @unittest.skipUnless(project.PROJECT.is_file(), 'Run after Scripts/bootstrap.sh')
    def test_xcodegen_keeps_one_reference_for_each_local_package(self):
        graph = project.parse(project.PROJECT.read_bytes())
        objects = graph['objects']
        refs = objects[graph['rootObject']]['packageReferences']
        paths = [objects[key]['relativePath'] for key in refs if objects[key]['isa'] == 'XCLocalSwiftPackageReference']
        self.assertCountEqual(paths, [
            'Packages/OhMyShotKit', 'Packages/OhMyShotKit/Sources', 'Packages/OhMyShotLive',
            'Packages/OhMyShotSupport', 'Packages/OhMyShotVLM/Sources/OMSVLM',
        ])
        targets = [item for item in objects.values() if item['isa'] == 'PBXNativeTarget']
        live_clients = [target['name'] for target in targets
                        for package in target.get('packageProductDependencies', [])
                        if objects[package].get('productName') == 'OMSLive']
        self.assertEqual(live_clients, ['OhMyShot'])
        for path in paths:
            self.assertTrue((project.PROJECT.parents[1] / path / 'Package.swift').is_file())
        for item in objects.values():
            if item['isa'] == 'PBXFileReference' and item.get('lastKnownFileType') == 'folder':
                self.assertNotIn(item.get('path'), paths)
