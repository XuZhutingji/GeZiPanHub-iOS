# -*- coding: utf-8 -*-
"""生成 FMHYCN.xcodeproj/project.pbxproj（不依赖 XcodeGen）。"""
import os

APP = "GeZi"
FILES = ["GeZiApp.swift", "Models.swift", "PanAPI.swift", "Downloader.swift",
         "Theme.swift", "RootView.swift", "ParseView.swift",
         "DownloadsView.swift", "LibraryView.swift", "SettingsView.swift",
         "PreviewView.swift", "LoginSheet.swift",
         "PanHubAPI.swift", "PanHubLoginSheet.swift", "SearchView.swift",
         "XunleiAPI.swift", "XunleiLoginSheet.swift"]
RESOURCES = ["Assets.xcassets"]

def uid(prefix, i):
    return f"{prefix}{i:022d}"

out = []
w = out.append
w("// !$*UTF8*$!")
w("{")
w("\tarchiveVersion = 1;")
w("\tclasses = {")
w("\t};")
w("\tobjectVersion = 56;")
w("\tobjects = {")

# BuildFile
w("\n/* Begin PBXBuildFile section */")
for i, f in enumerate(FILES, start=1):
    w(f'\t\t{uid("AA", i)} /* {f} in Sources */ = {{isa = PBXBuildFile; fileRef = {uid("BB", i)} /* {f} */; }};')
for i, f in enumerate(RESOURCES, start=len(FILES)+1):
    w(f'\t\t{uid("AA", i)} /* {f} in Resources */ = {{isa = PBXBuildFile; fileRef = {uid("BB", i)} /* {f} */; }};')
w("/* End PBXBuildFile section */")

# FileRef
w("\n/* Begin PBXFileReference section */")
for i, f in enumerate(FILES, start=1):
    w(f'\t\t{uid("BB", i)} /* {f} */ = {{isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = {f}; sourceTree = "<group>"; }};')
w(f'\t\t{uid("BB", len(FILES)+1)} /* Assets.xcassets */ = {{isa = PBXFileReference; lastKnownFileType = folder.assetcatalog; path = Assets.xcassets; sourceTree = "<group>"; }};')
w(f'\t\t{uid("BB", 90)} /* {APP}.app */ = {{isa = PBXFileReference; explicitFileType = wrapper.application; includeInIndex = 0; path = {APP}.app; sourceTree = BUILT_PRODUCTS_DIR; }};')
w("/* End PBXFileReference section */")

# Frameworks
w("\n/* Begin PBXFrameworksBuildPhase section */")
w(f'\t\t{uid("CC", 1)} /* Frameworks */ = {{')
w("\t\t\tisa = PBXFrameworksBuildPhase;")
w("\t\t\tbuildActionMask = 2147483647;")
w("\t\t\tfiles = (")
w("\t\t\t);")
w("\t\t\trunOnlyForDeploymentPostprocessing = 0;")
w("\t\t};")
w("/* End PBXFrameworksBuildPhase section */")

# Groups
w("\n/* Begin PBXGroup section */")
w(f'\t\t{uid("DD", 1)} = {{')
w("\t\t\tisa = PBXGroup;")
w("\t\t\tchildren = (")
w(f'\t\t\t\t{uid("DD", 2)} /* {APP} */,')
w(f'\t\t\t\t{uid("DD", 3)} /* Products */,')
w("\t\t\t);")
w('\t\t\tsourceTree = "<group>";')
w("\t\t};")
w(f'\t\t{uid("DD", 2)} /* {APP} */ = {{')
w("\t\t\tisa = PBXGroup;")
w("\t\t\tchildren = (")
for i, f in enumerate(FILES + RESOURCES, start=1):
    w(f'\t\t\t\t{uid("BB", i)} /* {f} */,')
w("\t\t\t);")
w(f'\t\t\tpath = {APP};')
w('\t\t\tsourceTree = "<group>";')
w("\t\t};")
w(f'\t\t{uid("DD", 3)} /* Products */ = {{')
w("\t\t\tisa = PBXGroup;")
w("\t\t\tchildren = (")
w(f'\t\t\t\t{uid("BB", 90)} /* {APP}.app */,')
w("\t\t\t);")
w("\t\t\tname = Products;")
w('\t\t\tsourceTree = "<group>";')
w("\t\t};")
w("/* End PBXGroup section */")

# Native target
w("\n/* Begin PBXNativeTarget section */")
w(f'\t\t{uid("EE", 1)} /* {APP} */ = {{')
w("\t\t\tisa = PBXNativeTarget;")
w(f'\t\t\tbuildConfigurationList = {uid("FF", 2)} /* Build configuration list for PBXNativeTarget "{APP}" */;')
w("\t\t\tbuildPhases = (")
w(f'\t\t\t\t{uid("CC", 2)} /* Sources */,')
w(f'\t\t\t\t{uid("CC", 1)} /* Frameworks */,')
w(f'\t\t\t\t{uid("CC", 3)} /* Resources */,')
w("\t\t\t);")
w("\t\t\tbuildRules = (")
w("\t\t\t);")
w("\t\t\tdependencies = (")
w("\t\t\t);")
w(f'\t\t\tname = {APP};')
w(f'\t\t\tproductName = {APP};')
w(f'\t\t\tproductReference = {uid("BB", 90)} /* {APP}.app */;')
w('\t\t\tproductType = "com.apple.product-type.application";')
w("\t\t};")
w("/* End PBXNativeTarget section */")

# Project
w("\n/* Begin PBXProject section */")
w(f'\t\t{uid("EE", 2)} /* Project object */ = {{')
w("\t\t\tisa = PBXProject;")
w("\t\t\tattributes = {")
w("\t\t\t\tBuildIndependentTargetsInParallel = 1;")
w("\t\t\t\tLastSwiftUpdateCheck = 1500;")
w("\t\t\t\tLastUpgradeCheck = 1500;")
w("\t\t\t\tTargetAttributes = {")
w(f'\t\t\t\t\t{uid("EE", 1)} = {{')
w("\t\t\t\t\t\tCreatedOnToolsVersion = 15.0;")
w("\t\t\t\t\t};")
w("\t\t\t\t};")
w("\t\t\t};")
w(f'\t\t\tbuildConfigurationList = {uid("FF", 1)} /* Build configuration list for PBXProject "{APP}" */;')
w('\t\t\tcompatibilityVersion = "Xcode 14.0";')
w('\t\t\tdevelopmentRegion = "zh-Hans";')
w("\t\t\thasScannedForEncodings = 0;")
w("\t\t\tknownRegions = (")
w('\t\t\t\t"zh-Hans",')
w("\t\t\t\ten,")
w("\t\t\t\tBase,")
w("\t\t\t);")
w(f'\t\t\tmainGroup = {uid("DD", 1)};')
w(f'\t\t\tproductRefGroup = {uid("DD", 3)} /* Products */;')
w('\t\t\tprojectDirPath = "";')
w('\t\t\tprojectRoot = "";')
w("\t\t\ttargets = (")
w(f'\t\t\t\t{uid("EE", 1)} /* {APP} */,')
w("\t\t\t);")
w("\t\t};")
w("/* End PBXProject section */")

# Resources
w("\n/* Begin PBXResourcesBuildPhase section */")
w(f'\t\t{uid("CC", 3)} /* Resources */ = {{')
w("\t\t\tisa = PBXResourcesBuildPhase;")
w("\t\t\tbuildActionMask = 2147483647;")
w("\t\t\tfiles = (")
for i, f in enumerate(RESOURCES, start=len(FILES)+1):
    w(f'\t\t\t\t{uid("AA", i)} /* {f} in Resources */,')
w("\t\t\t);")
w("\t\t\trunOnlyForDeploymentPostprocessing = 0;")
w("\t\t};")
w("/* End PBXResourcesBuildPhase section */")

# Sources
w("\n/* Begin PBXSourcesBuildPhase section */")
w(f'\t\t{uid("CC", 2)} /* Sources */ = {{')
w("\t\t\tisa = PBXSourcesBuildPhase;")
w("\t\t\tbuildActionMask = 2147483647;")
w("\t\t\tfiles = (")
for i, f in enumerate(FILES, start=1):
    w(f'\t\t\t\t{uid("AA", i)} /* {f} in Sources */,')
w("\t\t\t);")
w("\t\t\trunOnlyForDeploymentPostprocessing = 0;")
w("\t\t};")
w("/* End PBXSourcesBuildPhase section */")

COMMON = '''\t\t\t\tALWAYS_SEARCH_USER_PATHS = NO;
\t\t\t\tCLANG_ENABLE_MODULES = YES;
\t\t\t\tCLANG_ENABLE_OBJC_ARC = YES;
\t\t\t\tCOPY_PHASE_STRIP = NO;
\t\t\t\tENABLE_STRICT_OBJC_MSGSEND = YES;
\t\t\t\tGCC_C_LANGUAGE_STANDARD = gnu17;
\t\t\t\tGCC_NO_COMMON_BLOCKS = YES;
\t\t\t\tIPHONEOS_DEPLOYMENT_TARGET = 16.0;
\t\t\t\tMTL_FAST_MATH = YES;
\t\t\t\tSDKROOT = iphoneos;'''

w("\n/* Begin XCBuildConfiguration section */")
w(f'\t\t{uid("FF", 3)} /* Debug */ = {{')
w("\t\t\tisa = XCBuildConfiguration;")
w("\t\t\tbuildSettings = {")
w(COMMON)
w('\t\t\t\tDEBUG_INFORMATION_FORMAT = dwarf;')
w("\t\t\t\tENABLE_TESTABILITY = YES;")
w("\t\t\t\tGCC_DYNAMIC_NO_PIC = NO;")
w("\t\t\t\tGCC_OPTIMIZATION_LEVEL = 0;")
w("\t\t\t\tGCC_PREPROCESSOR_DEFINITIONS = (")
w('\t\t\t\t\t"DEBUG=1",')
w('\t\t\t\t\t"$(inherited)",')
w("\t\t\t\t);")
w("\t\t\t\tMTL_ENABLE_DEBUG_INFO = INCLUDE_SOURCE;")
w("\t\t\t\tONLY_ACTIVE_ARCH = YES;")
w('\t\t\t\tSWIFT_ACTIVE_COMPILATION_CONDITIONS = "DEBUG $(inherited)";')
w('\t\t\t\tSWIFT_OPTIMIZATION_LEVEL = "-Onone";')
w("\t\t\t};")
w("\t\t\tname = Debug;")
w("\t\t};")

w(f'\t\t{uid("FF", 4)} /* Release */ = {{')
w("\t\t\tisa = XCBuildConfiguration;")
w("\t\t\tbuildSettings = {")
w(COMMON)
w('\t\t\t\tDEBUG_INFORMATION_FORMAT = "dwarf-with-dsym";')
w("\t\t\t\tENABLE_NS_ASSERTIONS = NO;")
w("\t\t\t\tSWIFT_COMPILATION_MODE = wholemodule;")
w("\t\t\t\tVALIDATE_PRODUCT = YES;")
w("\t\t\t};")
w("\t\t\tname = Release;")
w("\t\t};")

TARGET = '''\t\t\t\tASSETCATALOG_COMPILER_APPICON_NAME = AppIcon;
\t\t\t\tASSETCATALOG_COMPILER_GLOBAL_ACCENT_COLOR_NAME = AccentColor;
\t\t\t\tCODE_SIGN_STYLE = Automatic;
\t\t\t\tCURRENT_PROJECT_VERSION = 6;
\t\t\t\tENABLE_PREVIEWS = YES;
\t\t\t\tGENERATE_INFOPLIST_FILE = YES;
\t\t\t\tINFOPLIST_KEY_CFBundleDisplayName = "鸽子下载";
\t\t\t\tINFOPLIST_KEY_LSSupportsOpeningDocumentsInPlace = YES;
\t\t\t\tINFOPLIST_KEY_UIApplicationSceneManifest_Generation = YES;
\t\t\t\tINFOPLIST_KEY_UIApplicationSupportsIndirectInputEvents = YES;
\t\t\t\tINFOPLIST_FILE = GeZi/Info.plist;
\t\t\t\tINFOPLIST_KEY_UILaunchScreen_Generation = YES;
\t\t\t\tINFOPLIST_KEY_UISupportedInterfaceOrientations_iPhone = "UIInterfaceOrientationPortrait";
\t\t\t\tIPHONEOS_DEPLOYMENT_TARGET = 16.0;
\t\t\t\tLD_RUNPATH_SEARCH_PATHS = (
\t\t\t\t\t"$(inherited)",
\t\t\t\t\t"@executable_path/Frameworks",
\t\t\t\t);
\t\t\t\tMARKETING_VERSION = 1.0.5;
\t\t\t\tPRODUCT_BUNDLE_IDENTIFIER = com.example.gezi;
\t\t\t\tPRODUCT_NAME = "$(TARGET_NAME)";
\t\t\t\tSWIFT_EMIT_LOC_STRINGS = YES;
\t\t\t\tSWIFT_VERSION = 5.0;
\t\t\t\tTARGETED_DEVICE_FAMILY = "1,2";'''

for i, cfg in ((5, "Debug"), (6, "Release")):
    w(f'\t\t{uid("FF", i)} /* {cfg} */ = {{')
    w("\t\t\tisa = XCBuildConfiguration;")
    w("\t\t\tbuildSettings = {")
    w(TARGET)
    w("\t\t\t};")
    w(f"\t\t\tname = {cfg};")
    w("\t\t};")
w("/* End XCBuildConfiguration section */")

w("\n/* Begin XCConfigurationList section */")
w(f'\t\t{uid("FF", 1)} /* Build configuration list for PBXProject "{APP}" */ = {{')
w("\t\t\tisa = XCConfigurationList;")
w("\t\t\tbuildConfigurations = (")
w(f'\t\t\t\t{uid("FF", 3)} /* Debug */,')
w(f'\t\t\t\t{uid("FF", 4)} /* Release */,')
w("\t\t\t);")
w("\t\t\tdefaultConfigurationIsVisible = 0;")
w("\t\t\tdefaultConfigurationName = Release;")
w("\t\t};")
w(f'\t\t{uid("FF", 2)} /* Build configuration list for PBXNativeTarget "{APP}" */ = {{')
w("\t\t\tisa = XCConfigurationList;")
w("\t\t\tbuildConfigurations = (")
w(f'\t\t\t\t{uid("FF", 5)} /* Debug */,')
w(f'\t\t\t\t{uid("FF", 6)} /* Release */,')
w("\t\t\t);")
w("\t\t\tdefaultConfigurationIsVisible = 0;")
w("\t\t\tdefaultConfigurationName = Release;")
w("\t\t};")
w("/* End XCConfigurationList section */")

w("\t};")
w(f'\trootObject = {uid("EE", 2)} /* Project object */;')
w("}")

root = os.path.join(os.path.dirname(__file__), "..")
proj = os.path.join(root, f"{APP}.xcodeproj")
os.makedirs(proj, exist_ok=True)
open(os.path.join(proj, "project.pbxproj"), "w").write("\n".join(out) + "\n")
print("pbxproj written", os.path.getsize(os.path.join(proj, "project.pbxproj")))
