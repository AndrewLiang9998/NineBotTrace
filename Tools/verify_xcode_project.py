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
    targets={field(s,'name'):(key,s) for key,s in objects.items() if 'isa = PBXNativeTarget;' in s}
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
            if any('PBXCopyFilesBuildPhase'==p for p in phase_types) or ids(target,'dependencies'):raise ValueError('single-slot app target unexpectedly embeds or depends on another target')
            required={'App/Assets.xcassets','App/PrivacyInfo.xcprivacy','App/Resources/DiagnosticTone0.wav','App/Resources/DiagnosticTone1.wav'}
            if not required.issubset(resources):raise ValueError(f'missing resource membership: {sorted(required-set(resources))}')
            for cfg_id in ids(obj(field(target,'buildConfigurationList')),'buildConfigurations'):
                cfg=obj(cfg_id)
                if not (root/field(cfg,'SWIFT_OBJC_BRIDGING_HEADER').replace('$(SRCROOT)/','')).is_file():raise ValueError('bridging header is missing')
                plist=plistlib.loads((root/field(cfg,'INFOPLIST_FILE')).read_bytes())
                if field(cfg,'MARKETING_VERSION')!=plist['CFBundleShortVersionString'] or field(cfg,'CURRENT_PROJECT_VERSION')!=plist['CFBundleVersion']:raise ValueError('App version differs from Xcode configuration')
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
