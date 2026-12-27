#!/usr/bin/env python3
"""Deterministic native Xcode project. No package-manager or third-party generator required."""
from pathlib import Path
import hashlib
import json
root = Path(__file__).resolve().parent.parent
objects = {}
def uid(key): return hashlib.sha256(key.encode()).hexdigest()[:24].upper()
def q(s): return json.dumps(s, ensure_ascii=False)
def obj(key, text):
    i=uid(key); objects[i]=text; return i
def array(items): return '(' + ','.join(items) + (',' if items else '') + ')'
def ref(path, kind='sourcecode.swift'):
    return obj('file:'+path, '{isa = PBXFileReference; lastKnownFileType = '+kind+'; path = '+q(path)+'; sourceTree = "<group>";}')
shared = sorted(p.relative_to(root).as_posix() for p in (root/'Shared').glob('*.swift'))
files = sorted(p.relative_to(root).as_posix() for folder in ['App','Keyboard','Tests','UITests'] for p in (root/folder).glob('*.swift')) + shared
native = sorted(p.relative_to(root).as_posix() for p in (root/'ThirdParty/PinyinDecoder/src').glob('*.cpp'))
refs={p:ref(p) for p in files}
bridge='Config/HostDocumentIdentifier'
refs[bridge+'.h']=ref(bridge+'.h', 'sourcecode.c.h')
refs[bridge+'.m']=ref(bridge+'.m', 'sourcecode.c.objc')
for p in native: refs[p]=ref(p, 'sourcecode.cpp.cpp')
resources=['Config/PrivacyInfo.xcprivacy']
appIconCatalog='App/Assets.xcassets'
refs[appIconCatalog]=ref(appIconCatalog, 'folder.assetcatalog')
pinyinResources=['ThirdParty/PinyinDecoder/Resources/dict_pinyin.dat','ThirdParty/PinyinDecoder/Resources/PinyinDecoder-NOTICE.txt',
                 'ThirdParty/Wanxiang/Resources/wanxiang-pinyin.sqlite','ThirdParty/Wanxiang/Resources/wanxiang-t9.sqlite','ThirdParty/Wanxiang/Resources/Wanxiang-LICENSE.txt',
                 'ThirdParty/Tatoeba/Resources/english-ngram.sqlite','ThirdParty/Tatoeba/Resources/Tatoeba-NOTICE.txt']
for p in pinyinResources: refs[p]=ref(p,'file')
for p in resources: refs[p]=ref(p,'text.xml' if p.endswith('xcprivacy') else 'file')
for p in ['Config/App-Info.plist','Config/Keyboard-Info.plist','Config/App.entitlements','Config/Keyboard.entitlements']: refs[p]=ref(p,'text.plist.xml')
def variant_group(key, name, entries):
    children = []
    for lang, path in entries:
        children.append(obj('lproj:'+key+':'+lang, '{isa = PBXFileReference; lastKnownFileType = text.plist.strings; name = '+q(lang)+'; path = '+q(path)+'; sourceTree = "<group>";}'))
    return obj('vgroup:'+key, '{isa = PBXVariantGroup; children = '+array(children)+'; name = '+q(name)+'; sourceTree = "<group>";}')
appInfoPlistStrings = variant_group('appInfoPlist', 'InfoPlist.strings', [
    ('en', 'Config/AppLocalization/en.lproj/InfoPlist.strings'),
    ('zh-Hans', 'Config/AppLocalization/zh-Hans.lproj/InfoPlist.strings'),
])
keyboardInfoPlistStrings = variant_group('keyboardInfoPlist', 'InfoPlist.strings', [
    ('en', 'Config/KeyboardLocalization/en.lproj/InfoPlist.strings'),
    ('zh-Hans', 'Config/KeyboardLocalization/zh-Hans.lproj/InfoPlist.strings'),
])
bundle_root='$(AICT_APP_BUNDLE_ID)'
project=uid('project'); app=uid('target:AIChatTranslator'); keyboard=uid('target:AITranslateKeyboard')
products=[]; targets=[]
def dependency(owner, target):
    proxy=obj('proxy:'+owner+target, '{isa = PBXContainerItemProxy; containerPortal = '+project+'; proxyType = 1; remoteGlobalIDString = '+target+'; remoteInfo = "Target";}')
    return obj('dep:'+owner+target, '{isa = PBXTargetDependency; target = '+target+'; targetProxy = '+proxy+';}')
def configs(key, settings):
    ids=[]
    for name in ['Debug','Release']:
        values=settings|{'SWIFT_OPTIMIZATION_LEVEL':'-Onone' if name=='Debug' else '-O','DEBUG_INFORMATION_FORMAT':'dwarf' if name=='Debug' else 'dwarf-with-dsym'}
        if name=='Debug': values|={'ENABLE_TESTABILITY':'YES','SWIFT_ACTIVE_COMPILATION_CONDITIONS':'DEBUG'}
        ids.append(obj(key+name, '{isa = XCBuildConfiguration; buildSettings = {'+' '.join(k+' = '+q(v)+';' for k,v in values.items())+'}; name = '+name+';}'))
    return obj('configs:'+key,'{isa = XCConfigurationList; buildConfigurations = '+array(ids)+'; defaultConfigurationIsVisible = 0; defaultConfigurationName = Release;}')
common={'SDKROOT':'iphoneos','IPHONEOS_DEPLOYMENT_TARGET':'17.0','SWIFT_VERSION':'6.0','TARGETED_DEVICE_FAMILY':'1','CODE_SIGN_STYLE':'Automatic','CURRENT_PROJECT_VERSION':'124','MARKETING_VERSION':'1.0.1','CLANG_ENABLE_MODULES':'YES','SWIFT_STRICT_CONCURRENCY':'complete','ENABLE_USER_SCRIPT_SANDBOXING':'YES','SUPPORTED_PLATFORMS':'iphoneos iphonesimulator','CLANG_CXX_LANGUAGE_STANDARD':'c++17','HEADER_SEARCH_PATHS':'$(inherited) $(SRCROOT)/ThirdParty/PinyinDecoder/include $(SRCROOT)/ThirdParty/PinyinDecoder/upstream-include','SWIFT_INCLUDE_PATHS':'$(inherited) $(SRCROOT)/ThirdParty/PinyinDecoder/include','OTHER_LDFLAGS':'$(inherited) -lc++'}
for name,folder,ptype,ext,bid in [
    ('AIChatTranslator','App','com.apple.product-type.application','app',bundle_root),
    ('AITranslateKeyboard','Keyboard','com.apple.product-type.app-extension','appex',bundle_root+'.keyboard'),
    ('TranslatorCoreTests','Tests','com.apple.product-type.bundle.unit-test','xctest',bundle_root+'.tests'),
    ('TranslatorUITests','UITests','com.apple.product-type.bundle.ui-testing','xctest',bundle_root+'.uitests')]:
    target=uid('target:'+name); targets.append(target)
    product=obj('product:'+name, '{isa = PBXFileReference; explicitFileType = '+('wrapper.application' if ext=='app' else 'wrapper.app-extension' if ext=='appex' else 'wrapper.cfbundle')+'; includeInIndex = 0; path = '+name+'.'+ext+'; sourceTree = BUILT_PRODUCTS_DIR;}'); products.append(product)
    sources=[p for p in files if p.startswith(folder+'/')]+(shared+native+[bridge+'.m'] if folder in ['App','Keyboard'] else [])
    # The hosted visual suite compiles this exact production view, never a copied mock UI.
    if folder=='Tests': sources += ['Keyboard/StandaloneKeyboardView.swift']
    builds=[obj('build:'+name+p,'{isa = PBXBuildFile; fileRef = '+refs[p]+';}') for p in sources]
    sourcephase=obj('sources:'+name,'{isa = PBXSourcesBuildPhase; buildActionMask = 2147483647; files = '+array(builds)+'; runOnlyForDeploymentPostprocessing = 0;}')
    rpaths=resources+[appIconCatalog]+pinyinResources if folder=='App' else ['Config/PrivacyInfo.xcprivacy']+pinyinResources if folder=='Keyboard' else []
    rbuilds=[obj('resource:'+name+p,'{isa = PBXBuildFile; fileRef = '+refs[p]+';}') for p in rpaths]
    if folder=='App': rbuilds.append(obj('resource:'+name+'InfoPlist.strings','{isa = PBXBuildFile; fileRef = '+appInfoPlistStrings+';}'))
    if folder=='Keyboard': rbuilds.append(obj('resource:'+name+'InfoPlist.strings','{isa = PBXBuildFile; fileRef = '+keyboardInfoPlistStrings+';}'))
    rphase=obj('resources:'+name,'{isa = PBXResourcesBuildPhase; buildActionMask = 2147483647; files = '+array(rbuilds)+'; runOnlyForDeploymentPostprocessing = 0;}')
    phases=[sourcephase,rphase]; deps=[]
    settings=common|{'PRODUCT_NAME':name,'PRODUCT_BUNDLE_IDENTIFIER':bid}
    if folder in ['App','Keyboard']:
        settings|={'INFOPLIST_FILE':'Config/'+folder+'-Info.plist','CODE_SIGN_ENTITLEMENTS':'Config/'+folder+'.entitlements','GENERATE_INFOPLIST_FILE':'NO'}
        settings['SWIFT_OBJC_BRIDGING_HEADER']='$(SRCROOT)/'+bridge+'.h'
    else:
        settings|={'GENERATE_INFOPLIST_FILE':'YES'}; deps=[dependency(name,app)]
    if folder=='App':
        settings['ASSETCATALOG_COMPILER_APPICON_NAME']='AppIcon'
        embedfile=obj('embedkeyboard','{isa = PBXBuildFile; fileRef = '+uid('product:AITranslateKeyboard')+'; settings = {ATTRIBUTES = (RemoveHeadersOnCopy,);};}')
        phases.append(obj('embedphase','{isa = PBXCopyFilesBuildPhase; buildActionMask = 2147483647; dstPath = ""; dstSubfolderSpec = 13; files = ('+embedfile+',); name = "Embed App Extensions"; runOnlyForDeploymentPostprocessing = 0;}'))
        deps=[dependency(name,keyboard)]
    if folder=='Keyboard': settings|={'APPLICATION_EXTENSION_API_ONLY':'YES','SKIP_INSTALL':'YES','LD_RUNPATH_SEARCH_PATHS':'$(inherited) @executable_path/Frameworks @executable_path/../../Frameworks'}
    if folder=='Tests': settings|={'TEST_HOST':'$(BUILT_PRODUCTS_DIR)/AIChatTranslator.app/$(BUNDLE_EXECUTABLE_FOLDER_PATH)/AIChatTranslator','BUNDLE_LOADER':'$(TEST_HOST)','OTHER_SWIFT_FLAGS':'$(inherited) -D KEYBOARD_VISUAL_TEST'}
    if folder == 'UITests': settings|={'TEST_TARGET_NAME':'AIChatTranslator'}
    config=configs(name,settings)
    obj('target:'+name,'{isa = PBXNativeTarget; buildConfigurationList = '+config+'; buildPhases = '+array(phases)+'; buildRules = (); dependencies = '+array(deps)+'; name = '+name+'; productName = '+name+'; productReference = '+product+'; productType = '+q(ptype)+';}')
productsGroup=obj('products','{isa = PBXGroup; children = '+array(products)+'; name = Products; sourceTree = "<group>";}')
mainGroup=obj('mainGroup','{isa = PBXGroup; children = '+array(list(refs.values())+[appInfoPlistStrings,keyboardInfoPlistStrings,productsGroup])+'; sourceTree = "<group>";}')
pc=configs('project',{
    'CLANG_WARN_DOCUMENTATION_COMMENTS':'YES','GCC_WARN_UNINITIALIZED_AUTOS':'YES_AGGRESSIVE',
    'GCC_WARN_UNUSED_VARIABLE':'YES','ENABLE_BITCODE':'NO',
    'AICT_APP_BUNDLE_ID':'com.sanj.transkey','AICT_APP_GROUP_ID':'group.$(AICT_APP_BUNDLE_ID)',
    'AICT_KEYCHAIN_PREFIX':'$(DEVELOPMENT_TEAM).',
})
obj('project','{isa = PBXProject; attributes = {BuildIndependentTargetsInParallel = YES; LastUpgradeCheck = 2630;}; buildConfigurationList = '+pc+'; compatibilityVersion = "Xcode 14.0"; developmentRegion = "zh-Hans"; hasScannedForEncodings = 0; knownRegions = (en,"zh-Hans",zh_CN,Base,); mainGroup = '+mainGroup+'; productRefGroup = '+productsGroup+'; projectDirPath = ""; projectRoot = ""; targets = '+array(targets)+';}')
xproj=root/'AIChatTranslator.xcodeproj'; xproj.mkdir(exist_ok=True)
(xproj/'project.pbxproj').write_text('// !$*UTF8*$!\n{archiveVersion = 1; classes = {}; objectVersion = 56; objects = {\n'+ '\n'.join(i+' = '+v+';' for i,v in objects.items())+'\n}; rootObject = '+project+';}\n')
scheme_dir=xproj/'xcshareddata/xcschemes'; scheme_dir.mkdir(parents=True,exist_ok=True)
def buildref(name): return '<BuildableReference BuildableIdentifier="primary" BlueprintIdentifier="'+uid('target:'+name)+'" BuildableName="'+name+('.app' if name=='AIChatTranslator' else '.xctest')+'" BlueprintName="'+name+'" ReferencedContainer="container:AIChatTranslator.xcodeproj"/>'
scheme='''<?xml version="1.0" encoding="UTF-8"?>
<Scheme LastUpgradeVersion="2630" version="1.7">
<BuildAction parallelizeBuildables="YES" buildImplicitDependencies="YES"><BuildActionEntries><BuildActionEntry buildForTesting="YES" buildForRunning="YES" buildForProfiling="YES" buildForArchiving="YES" buildForAnalyzing="YES">'''+buildref('AIChatTranslator')+'''</BuildActionEntry></BuildActionEntries></BuildAction>
<TestAction buildConfiguration="Debug" selectedDebuggerIdentifier="Xcode.DebuggerFoundation.Debugger.LLDB" selectedLauncherIdentifier="Xcode.IDEFoundation.Launcher.LLDB" shouldUseLaunchSchemeArgsEnv="YES"><Testables>'''+''.join('<TestableReference skipped="NO" parallelizable="NO">'+buildref(n)+'</TestableReference>' for n in ['TranslatorCoreTests','TranslatorUITests'])+'''</Testables></TestAction>
<LaunchAction buildConfiguration="Debug" selectedDebuggerIdentifier="Xcode.DebuggerFoundation.Debugger.LLDB" selectedLauncherIdentifier="Xcode.IDEFoundation.Launcher.LLDB" launchStyle="0" useCustomWorkingDirectory="NO" ignoresPersistentStateOnLaunch="NO" debugDocumentVersioning="YES" debugServiceExtension="internal" allowLocationSimulation="YES"><BuildableProductRunnable runnableDebuggingMode="0">'''+buildref('AIChatTranslator')+'''</BuildableProductRunnable></LaunchAction>
<ProfileAction buildConfiguration="Release" shouldUseLaunchSchemeArgsEnv="YES" savedToolIdentifier="" useCustomWorkingDirectory="NO" debugDocumentVersioning="YES"><BuildableProductRunnable runnableDebuggingMode="0">'''+buildref('AIChatTranslator')+'''</BuildableProductRunnable></ProfileAction>
<AnalyzeAction buildConfiguration="Debug"/><ArchiveAction buildConfiguration="Release" revealArchiveInOrganizer="YES"/>
</Scheme>'''
(scheme_dir/'AIChatTranslator.xcscheme').write_text(scheme)
print(xproj)
