#!/usr/bin/env python3
"""
Script to add FaceAlterAppTests target to the Xcode project.
This script modifies the pbxproj file to register the test target.
"""

import os
import json
import subprocess
import sys
from pathlib import Path

def add_test_target():
    """Add test target to Xcode project"""
    project_dir = Path(__file__).parent
    pbxproj_path = project_dir / "FaceAlterApp.xcodeproj" / "project.pbxproj"
    
    if not pbxproj_path.exists():
        print(f"❌ Project file not found: {pbxproj_path}")
        return False
    
    print(f"📁 Project path: {pbxproj_path}")
    
    # Try to read and parse the pbxproj file
    try:
        with open(pbxproj_path, 'r') as f:
            content = f.read()
        
        # Check if test target already exists
        if 'FaceAlterAppTests' in content:
            print("⚠️  Test target already exists in project")
            return True
        
        print("✅ Project file is readable")
        print(f"📊 File size: {len(content)} bytes")
        
        # Print first 50 lines to understand structure
        lines = content.split('\n')
        print("\n📋 First 50 lines of project structure:")
        for i, line in enumerate(lines[:50], 1):
            print(f"{i:3d}: {line[:100]}")
        
        # Check for PBXNativeTarget section
        if 'PBXNativeTarget' in content:
            print("\n✓ Found existing native targets")
        
        # Note: Full pbxproj modification is complex, recommend Xcode GUI
        print("\n⚠️  Full pbxproj modification is complex.")
        print("   Recommended approach:")
        print("   1. Open FaceAlterApp.xcodeproj in Xcode")
        print("   2. Select project > FaceAlterApp target")
        print("   3. Duplicate target")
        print("   4. Rename to FaceAlterAppTests")
        print("   5. Remove app files, keep only tests")
        print("   6. Set product type to Unit Testing Bundle")
        
        return False
        
    except Exception as e:
        print(f"❌ Error reading project file: {e}")
        return False

def verify_test_files():
    """Verify that test files exist"""
    test_dir = Path(__file__).parent / "FaceAlterAppTests"
    
    required_files = [
        "Info.plist",
        "FaceAlterAppTests.swift"
    ]
    
    print("\n📝 Verifying test files:")
    all_exist = True
    for filename in required_files:
        filepath = test_dir / filename
        if filepath.exists():
            size = filepath.stat().st_size
            print(f"  ✓ {filename} ({size} bytes)")
        else:
            print(f"  ✗ {filename} (missing)")
            all_exist = False
    
    return all_exist

def main():
    print("=" * 70)
    print("FaceAlterApp Test Target Setup")
    print("=" * 70)
    
    # Verify test files
    if not verify_test_files():
        print("\n❌ Some test files are missing")
        return 1
    
    print("\n" + "=" * 70)
    print("Analyzing Xcode Project")
    print("=" * 70)
    
    # Try to add test target
    if not add_test_target():
        print("\n" + "=" * 70)
        print("MANUAL SETUP REQUIRED")
        print("=" * 70)
        print("""
To complete test target setup:

1. Open Xcode:
   open FaceAlterApp.xcodeproj

2. Add test target:
   - Select FaceAlterApp target
   - Right-click > Duplicate
   - Rename to FaceAlterAppTests
   - Change product type to Unit Testing Bundle
   - Remove app source files
   - Add test files

3. Or use Xcode's built-in test creation:
   - Select FaceAlterApp target
   - Product > Scheme > Edit Scheme
   - Add Test action
   - Create new test target

4. After setup, run:
   xcodebuild test -scheme FaceAlterApp

For more details, see TESTING.md
""")
        return 1
    
    print("\n✅ Setup complete!")
    return 0

if __name__ == "__main__":
    sys.exit(main())
