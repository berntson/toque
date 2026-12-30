#!/usr/bin/env python3
"""Writes ios/Toque.xcodeproj/project.pbxproj: the app, the Safari extension and its content blockers.
Run it after adding a target or a build setting; new Swift files need nothing (Xcode reads the folders)."""
import hashlib, pathlib

APP = "$(TOQUE_APP_ID)"   # set in ios/Toque.xcconfig
BLOCKERS = 8   # PhoneContent.blockers

root = pathlib.Path(__file__).resolve().parent.parent / "ios"
uid = lambda s: hashlib.sha1(s.encode()).hexdigest()[:24].upper()
objects = {}

def add(key, isa, **f):
    objects[uid(key)] = {"isa": isa, **f}
    return uid(key)

def out(v, d=2):
    pad = "\t" * d
    if isinstance(v, dict): return "{\n" + "".join(f"{pad}\t{q(k)} = {out(x, d + 1)};\n" for k, x in v.items()) + pad + "}"
    if isinstance(v, list): return "(" + "".join(out(x, d) + ", " for x in v) + ")"
    return q(str(v))

def q(s): return s if s and all(c.isalnum() and c.isascii() or c in "._/" for c in s) else '"' + s.replace("\\", "\\\\").replace('"', '\\"').replace("\n", "\\n") + '"'

common = dict(CODE_SIGN_STYLE="Automatic", CURRENT_PROJECT_VERSION=1, MARKETING_VERSION=(root.parent / "VERSION").read_text().strip(), GENERATE_INFOPLIST_FILE="YES", SWIFT_VERSION="5.0",
              TARGETED_DEVICE_FAMILY="1,2", ENABLE_USER_SCRIPT_SANDBOXING="NO", INFOPLIST_KEY_CFBundleDisplayName="Toque")

def configs(key, debug, release, **more):
    return add(key + "configs", "XCConfigurationList", defaultConfigurationIsVisible=0, defaultConfigurationName="Release", buildConfigurations=[
        add(key + n, "XCBuildConfiguration", name=n, buildSettings=s, **more) for n, s in (("Debug", debug), ("Release", release))])

package = add("package", "XCLocalSwiftPackageReference", relativePath="..")
products, targets, groups = [], [], []

def folder(name, plist=True):
    k = "folder" + name
    if uid(k) not in objects:
        f = dict(path=name, sourceTree="<group>")
        add(k, "PBXFileSystemSynchronizedRootGroup", **f)
        groups.append(uid(k))
    return uid(k)

def target(name, src, bundle, settings, kind, ext, core, scripts=(), depends=(), embeds=()):
    product = add("product" + name, "PBXFileReference", explicitFileType="wrapper." + ("application" if ext == "app" else "app-extension"), includeInIndex=0, path=f"{name}.{ext}", sourceTree="BUILT_PRODUCTS_DIR")
    products.append(product)
    deps, files = [], []
    if core:
        deps = [add(p + name, "XCSwiftPackageProductDependency", productName=p) for p in core]
        files = [add("file" + p + name, "PBXBuildFile", productRef=d) for p, d in zip(core, deps)]
    phases = [add("sources" + name, "PBXSourcesBuildPhase", buildActionMask=2147483647, files=[], runOnlyForDeploymentPostprocessing=0),
              add("frameworks" + name, "PBXFrameworksBuildPhase", buildActionMask=2147483647, files=files, runOnlyForDeploymentPostprocessing=0),
              add("resources" + name, "PBXResourcesBuildPhase", buildActionMask=2147483647, files=[], runOnlyForDeploymentPostprocessing=0)]
    for i, (n, s) in enumerate(scripts):
        phases.append(add(f"script{i}{name}", "PBXShellScriptBuildPhase", name=n, alwaysOutOfDate=1, buildActionMask=2147483647, files=[], inputPaths=[], outputPaths=[], runOnlyForDeploymentPostprocessing=0, shellPath="/bin/sh", shellScript=s))
    if embeds:
        phases.append(add("embed" + name, "PBXCopyFilesBuildPhase", name="Embed Extensions", buildActionMask=2147483647, dstPath="", dstSubfolderSpec=13, runOnlyForDeploymentPostprocessing=0,
                          files=[add("embedded" + e, "PBXBuildFile", fileRef=uid("product" + e), settings={"ATTRIBUTES": ["RemoveHeadersOnCopy"]}) for e in embeds]))
    s = {**common, "PRODUCT_NAME": "$(TARGET_NAME)", "PRODUCT_BUNDLE_IDENTIFIER": bundle, **settings}
    t = add("target" + name, "PBXNativeTarget", name=name, productName=name, productReference=product, productType="com.apple.product-type." + kind,
            buildConfigurationList=configs(name, s, s), buildPhases=phases, buildRules=[],
            dependencies=[add("dep" + d, "PBXTargetDependency", target=uid("target" + d), targetProxy=add("proxy" + d, "PBXContainerItemProxy", containerPortal=uid("project"), proxyType=1, remoteGlobalIDString=uid("target" + d), remoteInfo=d)) for d in depends],
            fileSystemSynchronizedGroups=[folder(src)], packageProductDependencies=deps)
    targets.append(t)

copy = 'to="$TARGET_BUILD_DIR/$UNLOCALIZED_RESOURCES_FOLDER_PATH"\n'
runpath = "$(inherited) @executable_path/Frameworks @executable_path/../../Frameworks"
blockers = [f"Blocker{i}" for i in range(BLOCKERS)]
for i, b in enumerate(blockers):
    target(b, "Blocker", f"{APP}.blocker{i}", dict(INFOPLIST_FILE="Blocker.plist", CODE_SIGN_ENTITLEMENTS="Toque.entitlements", SKIP_INSTALL="YES", LD_RUNPATH_SEARCH_PATHS=runpath,
           INFOPLIST_KEY_CFBundleDisplayName=f"Blocker {i + 1}"), "app-extension", "appex", [])
target("ToqueSafari", "Safari", APP + ".safari", dict(INFOPLIST_FILE="Safari.plist", CODE_SIGN_ENTITLEMENTS="Toque.entitlements", SKIP_INSTALL="YES", LD_RUNPATH_SEARCH_PATHS=runpath), "app-extension", "appex", ["BrowserCore"],
       scripts=[("Scripts", copy + 'rm -rf "$to/blocking"; cp -R "$PROJECT_DIR/../Resources/blocking" "$to/"\ncp "$PROJECT_DIR/../Resources/blocking/smart.js" "$PROJECT_DIR/../Resources/blocking/gaps.js" "$PROJECT_DIR/../Resources/blocking/whole.js" "$to/"\n"$PROJECT_DIR/../scripts/ios-scriptlets.py" "$PROJECT_DIR/../Resources/blocking/scriptlets.js" "$to/scriptlets.js"\ncp "$PROJECT_DIR/Toque/Assets.xcassets/AppIcon.appiconset/icon.png" "$to/icon.png"\n')])
target("Toque", "Toque", APP, dict(INFOPLIST_FILE="Toque.plist", CODE_SIGN_ENTITLEMENTS="$(TOQUE_ENTITLEMENTS)", ASSETCATALOG_COMPILER_APPICON_NAME="AppIcon", LD_RUNPATH_SEARCH_PATHS="$(inherited) @executable_path/Frameworks",
       INFOPLIST_KEY_UIApplicationSceneManifest_Generation="YES", INFOPLIST_KEY_UILaunchScreen_Generation="YES", INFOPLIST_KEY_UISupportedInterfaceOrientations="UIInterfaceOrientationPortrait UIInterfaceOrientationLandscapeLeft UIInterfaceOrientationLandscapeRight",
       INFOPLIST_KEY_UISupportedInterfaceOrientations_iPad="UIInterfaceOrientationPortrait UIInterfaceOrientationPortraitUpsideDown UIInterfaceOrientationLandscapeLeft UIInterfaceOrientationLandscapeRight",
       INFOPLIST_KEY_NSCameraUsageDescription="A website you are using asks for the camera.", INFOPLIST_KEY_NSMicrophoneUsageDescription="A website you are using asks for the microphone.",
       INFOPLIST_KEY_NSLocationWhenInUseUsageDescription="A website you are using asks where you are.", INFOPLIST_KEY_NSPhotoLibraryAddUsageDescription="Saves a picture from a page."), "application", "app", ["BrowserCore", "CloudSync", "Extras"],
       scripts=[("Page scripts", copy + 'rm -rf "$to/blocking" "$to/vendor"; mkdir -p "$to/vendor"\ncp -R "$PROJECT_DIR/../Resources/blocking" "$to/"\ncp -R "$PROJECT_DIR/../Resources/vendor/darkreader.js" "$PROJECT_DIR/../Resources/vendor/readability" "$to/vendor/"\nrm -rf "$to/site-lists"; [ ! -d "$PROJECT_DIR/../BoltOns/site-lists" ] || cp -R "$PROJECT_DIR/../BoltOns/site-lists" "$to/"\n')],
       depends=blockers + ["ToqueSafari"], embeds=blockers + ["ToqueSafari"])
targets = targets[-1:] + targets[:-1]

plists = [add("file" + n, "PBXFileReference", lastKnownFileType="text.plist.xml", path=n, sourceTree="<group>") for n in ("Toque.plist", "Blocker.plist", "Safari.plist", "Toque.entitlements", "Cloud.entitlements")]
plists.append(add("xcconfig", "PBXFileReference", lastKnownFileType="text.xcconfig", path="Toque.xcconfig", sourceTree="<group>"))
main = add("main", "PBXGroup", children=groups + plists + [add("products", "PBXGroup", children=products, name="Products", sourceTree="<group>")], sourceTree="<group>")
base = dict(CLANG_ENABLE_MODULES="YES", IPHONEOS_DEPLOYMENT_TARGET="26.2", SDKROOT="iphoneos", ALWAYS_SEARCH_USER_PATHS="NO")
add("project", "PBXProject", attributes={"BuildIndependentTargetsInParallel": 1, "LastUpgradeCheck": 2700}, developmentRegion="en", knownRegions=["en", "Base"], hasScannedForEncodings=0, mainGroup=main,
    minimizedProjectReferenceProxies=1, preferredProjectObjectVersion=77, packageReferences=[package], productRefGroup=uid("products"), projectDirPath="", projectRoot="", targets=targets,
    buildConfigurationList=configs("project", {**base, "DEBUG_INFORMATION_FORMAT": "dwarf", "ENABLE_TESTABILITY": "YES", "GCC_OPTIMIZATION_LEVEL": 0, "ONLY_ACTIVE_ARCH": "YES", "SWIFT_ACTIVE_COMPILATION_CONDITIONS": "DEBUG $(inherited)", "SWIFT_OPTIMIZATION_LEVEL": "-Onone"},
                                   {**base, "DEBUG_INFORMATION_FORMAT": "dwarf-with-dsym", "SWIFT_COMPILATION_MODE": "wholemodule", "VALIDATE_PRODUCT": "YES"},
                                   baseConfigurationReference=uid("xcconfig")))
p = root / "Toque.xcodeproj"
p.mkdir(exist_ok=True)
(p / "project.pbxproj").write_text("// !$*UTF8*$!\n" + out(dict(archiveVersion=1, classes={}, objectVersion=77, objects=objects, rootObject=uid("project")), 0) + "\n")
