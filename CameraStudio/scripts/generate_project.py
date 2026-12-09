#!/usr/bin/env python3
"""生成无第三方依赖的双平台 Xcode 工程；业务代码由本地 Swift Package 管理。"""
from pathlib import Path
import hashlib

root = Path(__file__).resolve().parents[1]
objects = {}
def uid(key): return hashlib.sha1(key.encode()).hexdigest()[:24].upper()
def add(key, value):
    objects[uid(key)] = value
    return uid(key)
def array(items): return '(' + ', '.join(items) + ',)'

a = add('core', '{isa = XCLocalSwiftPackageReference; relativePath = Packages/CameraStudioCore;}')
b = add('adapters', '{isa = XCLocalSwiftPackageReference; relativePath = Packages/PlatformAdapters;}')
privacy = add('Macprivacy', '{isa = PBXFileReference; lastKnownFileType = text.xml; path = Apps/PrivacyInfo.xcprivacy; sourceTree = SOURCE_ROOT;}')
products=[]
groups=[]
targets=[]
for platform, app, adapter, sdk, deployment in [
    ('Mac', 'MacApp', 'MacPlatformAdapters', 'macosx', 'MACOSX_DEPLOYMENT_TARGET = 14.0;'),
    ('iPad', 'iPadApp', 'iPadPlatformAdapters', 'iphoneos', 'IPHONEOS_DEPLOYMENT_TARGET = 17.0; TARGETED_DEVICE_FAMILY = "1,2"; SUPPORTS_MACCATALYST = NO;')
]:
    name='CameraStudio'+platform
    source=add(platform+'source', '{isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = CameraStudioApp.swift; sourceTree = "<group>";}')
    assets=add(platform+'assets', '{isa = PBXFileReference; lastKnownFileType = folder.assetcatalog; path = Resources/Assets.xcassets; sourceTree = "<group>";}')
    assetbuild=add(platform+'assetbuild','{isa = PBXBuildFile; fileRef = '+assets+';}')
    resource_files = [assetbuild, add(platform+'privacybuild', '{isa = PBXBuildFile; fileRef = '+privacy+';}')]
    resources=add(platform+'resources','{isa = PBXResourcesBuildPhase; buildActionMask = 2147483647; files = '+array(resource_files)+'; runOnlyForDeploymentPostprocessing = 0;}')
    groups.append(add(platform+'group', '{isa = PBXGroup; children = '+array([source, assets])+'; path = Apps/'+app+'; sourceTree = "<group>";}'))
    product=add(platform+'product', '{isa = PBXFileReference; explicitFileType = wrapper.application; path = '+name+'.app; sourceTree = BUILT_PRODUCTS_DIR;}')
    products.append(product)
    build=add(platform+'build', '{isa = PBXBuildFile; fileRef = '+source+';}')
    sources=add(platform+'sources', '{isa = PBXSourcesBuildPhase; buildActionMask = 2147483647; files = '+array([build])+'; runOnlyForDeploymentPostprocessing = 0;}')
    deps=[]; links=[]
    for lib in ['SharedContracts', 'SharedFeatures', 'Infrastructure', 'CameraEngine', 'CaptureEngine', adapter]:
        dep=add(platform+lib, '{isa = XCSwiftPackageProductDependency; package = '+(b if lib==adapter else a)+'; productName = '+lib+';}')
        deps.append(dep)
        links.append(add(platform+lib+'link','{isa = PBXBuildFile; productRef = '+dep+';}'))
    frameworks=add(platform+'frameworks', '{isa = PBXFrameworksBuildPhase; buildActionMask = 2147483647; files = '+array(links)+'; runOnlyForDeploymentPostprocessing = 0;}')
    configs=[]
    for mode in ['Debug', 'Release']:
        mac_settings = ('CODE_SIGN_ENTITLEMENTS = Apps/MacApp/CameraStudio.entitlements; '
                        'ENABLE_HARDENED_RUNTIME = YES;') if platform == 'Mac' else ''
        # 保持 Debug 使用原开发图库，Mac App Store 使用 Archive 的 Release 配置。
        sandbox = 'YES; ENABLE_USER_SELECTED_FILES = readwrite' if platform == 'Mac' and mode == 'Release' else 'NO'
        settings=f'''PRODUCT_NAME = "$(TARGET_NAME)"; PRODUCT_BUNDLE_IDENTIFIER = com.imagelab.{name};
            SDKROOT = {sdk}; {deployment} SWIFT_VERSION = 6.0; GENERATE_INFOPLIST_FILE = YES;
            INFOPLIST_FILE = Apps/{app}/Info.plist; {mac_settings} ASSETCATALOG_COMPILER_APPICON_NAME = AppIcon;
            CODE_SIGN_STYLE = Automatic; CURRENT_PROJECT_VERSION = 1; MARKETING_VERSION = 0.1.0;
            INFOPLIST_KEY_CFBundleDisplayName = CameraStudio;
            INFOPLIST_KEY_NSCameraUsageDescription = "用于连接 Nikon USB 相机。";
            INFOPLIST_KEY_NSPhotoLibraryUsageDescription = "用于从连接的 Nikon USB 相机导入照片至 CameraStudio。";
            INFOPLIST_KEY_UIApplicationSceneManifest_Generation = YES;
            INFOPLIST_KEY_UILaunchScreen_Generation = YES;
            SWIFT_ACTIVE_COMPILATION_CONDITIONS = "{'DEBUG' if mode=='Debug' else ''}";
            SWIFT_OPTIMIZATION_LEVEL = "{'-Onone' if mode=='Debug' else '-O'}";
            ENABLE_APP_SANDBOX = {sandbox}; ONLY_ACTIVE_ARCH = {"YES" if mode=="Debug" else "NO"};'''
        configs.append(add(platform+mode, '{isa = XCBuildConfiguration; buildSettings = {'+settings+'}; name = '+mode+';}'))
    configlist=add(platform+'configs','{isa = XCConfigurationList; buildConfigurations = '+array(configs)+'; defaultConfigurationIsVisible = 0; defaultConfigurationName = Release;}')
    targets.append(add(platform+'target','{isa = PBXNativeTarget; buildConfigurationList = '+configlist+'; buildPhases = '+array([sources,frameworks,resources])+'; buildRules = (); dependencies = (); name = '+name+'; packageProductDependencies = '+array(deps)+'; productName = '+name+'; productReference = '+product+'; productType = "com.apple.product-type.application";}'))
productgroup=add('products','{isa = PBXGroup; children = '+array(products)+'; name = Products; sourceTree = "<group>";}')
main=add('main','{isa = PBXGroup; children = '+array(groups+[privacy, productgroup])+'; sourceTree = "<group>";}')
configs=[add('project'+mode,'{isa = XCBuildConfiguration; buildSettings = {CLANG_ENABLE_MODULES = YES;}; name = '+mode+';}') for mode in ['Debug','Release']]
configlist=add('projectconfigs','{isa = XCConfigurationList; buildConfigurations = '+array(configs)+'; defaultConfigurationIsVisible = 0; defaultConfigurationName = Release;}')
project=add('project','{isa = PBXProject; attributes = {LastUpgradeCheck = 1600;}; buildConfigurationList = '+configlist+'; compatibilityVersion = "Xcode 14.0"; developmentRegion = zh_CN; knownRegions = (en, zh_CN, Base); mainGroup = '+main+'; productRefGroup = '+productgroup+'; projectDirPath = ""; projectRoot = ""; packageReferences = '+array([a,b])+'; targets = '+array(targets)+';}')
path=root/'CameraStudio.xcodeproj'
path.mkdir(exist_ok=True)
(path/'project.pbxproj').write_text('// !$*UTF8*$!\n{archiveVersion = 1; classes = {}; objectVersion = 56; objects = {\n'+'\n'.join(k+' = '+v+';' for k,v in objects.items())+'\n}; rootObject = '+project+';}\n')
for platform in ['Mac','iPad']:
    name='CameraStudio'+platform
    reference=f'<BuildableReference BuildableIdentifier="primary" BlueprintIdentifier="{uid(platform+"target")}" BuildableName="{name}.app" BlueprintName="{name}" ReferencedContainer="container:CameraStudio.xcodeproj"/>'
    schemes=path/'xcshareddata/xcschemes'
    schemes.mkdir(parents=True,exist_ok=True)
    (schemes/(name+'.xcscheme')).write_text(f'''<?xml version="1.0" encoding="UTF-8"?>
<Scheme LastUpgradeVersion="1600" version="1.3">
<BuildAction parallelizeBuildables="YES" buildImplicitDependencies="YES"><BuildActionEntries><BuildActionEntry buildForTesting="YES" buildForRunning="YES" buildForProfiling="YES" buildForArchiving="YES" buildForAnalyzing="YES">{reference}</BuildActionEntry></BuildActionEntries></BuildAction>
<LaunchAction buildConfiguration="Debug" selectedDebuggerIdentifier="Xcode.DebuggerFoundation.Debugger.LLDB" selectedLauncherIdentifier="Xcode.IDEFoundation.Launcher.LLDB" launchStyle="0" useCustomWorkingDirectory="NO" ignoresPersistentStateOnLaunch="NO" debugDocumentVersioning="YES" allowLocationSimulation="YES"><BuildableProductRunnable runnableDebuggingMode="0">{reference}</BuildableProductRunnable></LaunchAction>
<ProfileAction buildConfiguration="Release" shouldUseLaunchSchemeArgsEnv="YES" savedToolIdentifier="" useCustomWorkingDirectory="NO" debugDocumentVersioning="YES"><BuildableProductRunnable runnableDebuggingMode="0">{reference}</BuildableProductRunnable></ProfileAction>
<AnalyzeAction buildConfiguration="Debug"/><ArchiveAction buildConfiguration="Release" revealArchiveInOrganizer="YES"/>
</Scheme>''')
print(path)
