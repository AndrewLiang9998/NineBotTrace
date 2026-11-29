#!/usr/bin/env python3
"""Check the actual source/resource build lists, not just Swift syntax.

This project's PBX objects are single-line OpenStep plist records. Unsupported
layout fails closed. This check does not replace xcodebuild or Apple SDK checks.
"""
import collections
import plistlib
import re
import sys
import xml.etree.ElementTree as ET
from pathlib import Path

ROOT=Path(__file__).resolve().parents[1]

def verify(root=ROOT):
    root=Path(root)
    app_plist=plistlib.loads((root/'App/Info.plist').read_bytes())
    app_version=app_plist.get('CFBundleShortVersionString')
    app_build=app_plist.get('CFBundleVersion')
    if not isinstance(app_version,str) or not re.fullmatch(r'[0-9]+(?:\.[0-9]+){1,2}',app_version) or not isinstance(app_build,str) or not re.fullmatch(r'[1-9][0-9]*',app_build):
        raise ValueError('App version/build must be concrete numeric strings')
    project=root/'NineBotTrace.xcodeproj/project.pbxproj'
    text=project.read_text(encoding='utf-8')
    pairs=re.findall(r'(?m)^([A-F0-9]{24})\s*=\s*\{([^\n]+)\};\s*$',text)
    objects=dict(pairs)
    if not objects or len(objects)!=len(pairs): raise ValueError('missing or duplicate PBX object IDs')
    def obj(key):
        if key not in objects: raise ValueError(f'missing PBX object {key}')
        return objects[key]
    def field(s,k):
        m=re.search(r'\b'+re.escape(k)+r'\s*=\s*(?:"([^"]*)"|([^;\s]+))\s*;',s)
        if not m: raise ValueError(f'missing field {k}')
        return m.group(1) if m.group(1) is not None else m.group(2)
    def ids(s,k):
        m=re.search(r'\b'+re.escape(k)+r'\s*=\s*\(([^)]*)\)\s*;',s)
        if not m: raise ValueError(f'missing list {k}')
        a=[x.strip() for x in m.group(1).split(',') if x.strip()]
        if any(not re.fullmatch(r'[A-F0-9]{24}',x) for x in a) or len(a)!=len(set(a)): raise ValueError(f'invalid or duplicate {k}')
        return a
    target_objects=[(key,s) for key,s in objects.items() if 'isa = PBXNativeTarget;' in s]
    targets={field(s,'name'):(key,s) for key,s in target_objects}
    if len(targets)!=len(target_objects):raise ValueError('duplicate native target names')
    if 'NineBotTrace' not in targets: raise ValueError('missing app target')
    result={}
    for name,(target_id,target) in targets.items():
        sources=[];resources=[];phase_types=[]
        for phase_id in ids(target,'buildPhases'):
            phase=obj(phase_id);kind=field(phase,'isa');phase_types.append(kind)
            if kind not in ('PBXSourcesBuildPhase','PBXResourcesBuildPhase'):continue
            paths=sources if kind=='PBXSourcesBuildPhase' else resources
            for build_id in ids(phase,'files'):
                build=obj(build_id)
                if field(build,'isa')!='PBXBuildFile':raise ValueError(f'invalid build file {build_id}')
                ref=obj(field(build,'fileRef'))
                if field(ref,'isa')!='PBXFileReference':raise ValueError('build entry is not a file reference')
                path=field(ref,'path');p=Path(path)
                if p.is_absolute() or '..' in p.parts or not (root/p).exists():raise ValueError(f'{name}: missing or unsafe file {path}')
                paths.append(path)
        # Swift compiler uses basename identity per target. Case-fold too for common Mac filesystems.
        for paths,category in ((sources,'source'),(resources,'resource')):
            names=collections.Counter(Path(p).name.casefold() for p in paths)
            duplicates=sorted(k for k,v in names.items() if v>1)
            if duplicates:raise ValueError(f'{name}: duplicate {category} basename: {", ".join(duplicates)}')
        if name=='NineBotTrace':
            expected={p.relative_to(root).as_posix() for d in ('App','Core') for p in (root/d).rglob('*.swift')}
            actual=set(sources)
            if not expected.issubset(actual):raise ValueError(f'uncompiled App/Core sources: {sorted(expected-actual)}')
            required_sources=expected|{'ArchiveReader/ArchiveReader.c','LiveActivity/CaptureActivityAttributes.swift'}
            if actual!=required_sources:raise ValueError(f'unexpected or missing app source membership: {sorted(actual^required_sources)}')
            if any('PBXCopyFilesBuildPhase'==p for p in phase_types) or ids(target,'dependencies'):raise ValueError('single-slot app target unexpectedly embeds or depends on another target')
            required={'App/Assets.xcassets','App/PrivacyInfo.xcprivacy','App/Resources/DiagnosticTone0.wav','App/Resources/DiagnosticTone1.wav','App/Resources/ReturnKeyLab.html'}
            if not required.issubset(resources):raise ValueError(f'missing resource membership: {sorted(required-set(resources))}')
            for cfg_id in ids(obj(field(target,'buildConfigurationList')),'buildConfigurations'):
                cfg=obj(cfg_id)
                if not (root/field(cfg,'SWIFT_OBJC_BRIDGING_HEADER').replace('$(SRCROOT)/','')).is_file():raise ValueError('bridging header is missing')
                if field(cfg,'PRODUCT_BUNDLE_IDENTIFIER')!='$(NBT_BUNDLE_ID)' or field(cfg,'CODE_SIGN_STYLE')!='Automatic':
                    raise ValueError('App bundle identity or signing configuration drifted')
                if not (root/field(cfg,'CODE_SIGN_ENTITLEMENTS')).is_file():
                    raise ValueError('App entitlements file missing')
                plist=plistlib.loads((root/field(cfg,'INFOPLIST_FILE')).read_bytes())
                if field(cfg,'MARKETING_VERSION')!=plist['CFBundleShortVersionString'] or field(cfg,'CURRENT_PROJECT_VERSION')!=plist['CFBundleVersion']:raise ValueError('App version differs from Xcode configuration')
        for cfg_id in ids(obj(field(target,'buildConfigurationList')),'buildConfigurations'):
            cfg=obj(cfg_id)
            if field(cfg,'IPHONEOS_DEPLOYMENT_TARGET')!='17.0' or field(cfg,'TARGETED_DEVICE_FAMILY')!='1':
                raise ValueError(f'{name}: unexpected iPhone minimum OS or device family')
            if field(cfg,'SWIFT_VERSION')!='5.0':raise ValueError(f'{name}: Swift language mode drifted')
            if name=='NineBotTraceLiveActivity':
                if field(cfg,'MARKETING_VERSION')!=app_version or field(cfg,'CURRENT_PROJECT_VERSION')!=app_build:
                    raise ValueError('Live Activity version differs from app')
                if field(cfg,'PRODUCT_BUNDLE_IDENTIFIER')!='$(NBT_BUNDLE_ID).liveactivity' or field(cfg,'APPLICATION_EXTENSION_API_ONLY')!='YES':
                    raise ValueError('Live Activity identity or extension-only setting drifted')
                plist=plistlib.loads((root/field(cfg,'INFOPLIST_FILE')).read_bytes())
                if plist.get('CFBundleShortVersionString') not in (app_version,'$(MARKETING_VERSION)') or plist.get('CFBundleVersion') not in (app_build,'$(CURRENT_PROJECT_VERSION)'):
                    raise ValueError('Live Activity plist version differs from app')
                if plist.get('NSExtension',{}).get('NSExtensionPointIdentifier')!='com.apple.widgetkit-extension':
                    raise ValueError('Live Activity extension point drifted')
            elif name=='NineBotTraceUITests':
                if field(cfg,'PRODUCT_BUNDLE_IDENTIFIER')!='$(NBT_BUNDLE_ID).uitests' or field(cfg,'TEST_TARGET_NAME')!='NineBotTrace':
                    raise ValueError('UI test host or identity drifted')
        result[name]={'sources':len(sources),'resources':len(resources)}
    scheme=ET.parse(root/'NineBotTrace.xcodeproj/xcshareddata/xcschemes/NineBotTrace.xcscheme')
    expected=targets['NineBotTrace'][0]
    if not any(ref.get('BlueprintIdentifier')==expected for ref in scheme.findall('./BuildAction/BuildActionEntries/BuildActionEntry/BuildableReference')):raise ValueError('scheme does not build app target')
    for ref in scheme.iter('BuildableReference'):
        obj(ref.get('BlueprintIdentifier'))
    return result

if __name__=='__main__':
    try:
        for name,info in verify().items():print(f'PASS: {name}: {info["sources"]} source files, {info["resources"]} resources, no duplicate basenames')
    except (OSError,ValueError,KeyError,ET.ParseError) as e:sys.exit(f'Xcode project preflight FAILED: {e}')
