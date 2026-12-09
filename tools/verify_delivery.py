#!/usr/bin/env python3
"""Verify final deb bytes, primary Mach-O architectures and macOS signatures."""
import hashlib,json,platform,plistlib,struct,subprocess,tempfile
from pathlib import Path
from package import ROOT,VERSION,PACKAGE_ID,PACKAGE_NAME,LEGACY_PACKAGE_ID,CONFLICT_PACKAGE_IDS,BASELINES,deb_members,archive,control_version
from retained_modules import verify_retained_entries
from test_settings import verify_settings_entries
from sileo_icon import verify as verify_sileo_icon


def verify():
    assert platform.system()=='Darwin', 'Run final codesign verification on macOS'
    reports=[]
    with tempfile.TemporaryDirectory(prefix='c18-final-signatures-') as temporary:
        for arch,prefix,_ in BASELINES:
            path=ROOT/'dist'/f'{PACKAGE_ID}_{VERSION}_iphoneos-{arch}.deb'
            raw=path.read_bytes();members=deb_members(raw)
            data=archive(next(v for k,v in members.items() if k.startswith('data.tar')))
            control=archive(next(v for k,v in members.items() if k.startswith('control.tar')))
            retained=verify_retained_entries(data,prefix)
            settings=verify_settings_entries(data,prefix,require_adapter=True)
            metadata=control['control'][1]
            icon_report=verify_sileo_icon(data,prefix,metadata)
            assert f'Architecture: iphoneos-{arch}'.encode() in metadata
            assert control_version(metadata)==VERSION.encode()
            fields=dict(line.split(b':',1) for line in metadata.splitlines() if b':' in line)
            assert fields[b'Package'].strip()==PACKAGE_ID.encode()
            assert fields[b'Author'].strip()==fields[b'Maintainer'].strip()==b'Ning'
            assert fields[b'Name'].strip()==PACKAGE_NAME.encode()
            for field in (b'Conflicts',b'Replaces'):
                for cid in CONFLICT_PACKAGE_IDS:
                    assert cid.encode() in fields[field], (field, cid)
            assert LEGACY_PACKAGE_ID.encode() in fields[b'Provides']
            # Verify all 4 layers of iOS 27.3 assets are physically inside the deb
            app_sup=prefix+'Library/Application Support/ControlCenter18/'
            pkg27_manifest=json.loads((ROOT/'Resources/Packages27/manifest.json').read_text(encoding='utf-8'))
            for ca_name,meta in pkg27_manifest['packages'].items():
                for rel,sha in meta['files'].items():
                    key=app_sup+'Packages/'+ca_name+'/'+rel
                    assert key in data and hashlib.sha256(data[key][1]).hexdigest()==sha, key
            for fn in ('moduleFill.visualstyleset','moduleStroke.visualstyleset'):
                key=app_sup+'Materials.bundle/'+fn
                assert data[key][1]==(ROOT/'Resources/Materials27'/fn).read_bytes(), key
            specs=json.loads((ROOT/'Resources/Glyphs27/baseline_symbols_spec.json').read_text(encoding='utf-8'))
            assert len(specs)==65
            for item in specs:
                rel=item['rel_path']
                key=app_sup+'Symbols/'+rel
                expected=(ROOT/'build/Glyphs27Out/SymbolsReplacement'/rel).read_bytes()
                assert data[key][1]==expected, key
            sym27_idx_key=app_sup+'Symbols27/index.json'
            assert sym27_idx_key in data
            sym27_idx=json.loads(data[sym27_idx_key][1].decode('utf-8'))
            assert sym27_idx['count']>=360
            pack_name=sym27_idx.get('pack')
            if pack_name:
                assert pack_name=='glyphs27.a8', pack_name
                pack_key=app_sup+'Symbols27/'+pack_name
                assert pack_key in data, pack_key
                pack_bytes=data[pack_key][1]
                assert len(pack_bytes)==sym27_idx.get('packSize'), (len(pack_bytes), sym27_idx.get('packSize'))
                for sym,meta in sym27_idx['symbols'].items():
                    for field in ('reg','bold'):
                        rec=meta.get(field)
                        assert isinstance(rec,list) and len(rec)==3, (sym,field,rec)
                        off,w,h=rec
                        assert w>0 and h>0 and off>=0 and off+w*h<=len(pack_bytes), (sym,field,rec)
                        assert any(pack_bytes[off:off+w*h]), (sym,field,'empty alpha')
            else:
                for sym,meta in sym27_idx['symbols'].items():
                    assert (app_sup+'Symbols27/'+meta['file']) in data, sym
                    assert (app_sup+'Symbols27/'+meta['boldFile']) in data, sym
            folder=prefix+'Library/MobileSubstrate/DynamicLibraries/'
            assert not any(folder+n in data for n in ('C18PowerMenu.dylib','C18PowerMenu.plist','C18PowerMenu.dylib.roothidepatch'))
            companion=data[folder+'C18ConnectivityFive.dylib'][1]
            for filename in ("GlassPlatter-LICENSE", "GlassPlatter-NOTICE"):
                assert data[prefix+"usr/share/doc/"+PACKAGE_ID+"/"+filename][1]==(ROOT/filename).read_bytes()
            for recipe_name in ("c18LightBackdrop.materialrecipe", "c18DarkBackdrop.materialrecipe"):
                backdrop_recipe=prefix+"Library/Application Support/ControlCenter18/Materials.bundle/"+recipe_name
                raw_recipe=data[backdrop_recipe][1]
                assert raw_recipe.startswith(b'bplist00'), f'Expected binary plist for {recipe_name}'
                assert plistlib.loads(raw_recipe)==plistlib.loads((ROOT/"Resources"/recipe_name).read_bytes())
            # DataSwitch still uses UIKit alerts; check only deleted power classes.
            assert b'C18PowerRequest' not in companion and b'C18PowerPresenterHook' not in companion
            assert b'C18PowerSafe' not in companion and b'.C18SafeMode' not in companion
            assert '安全模式'.encode('utf-16le') not in companion
            names=[folder+n for n in ('ControlCenter18.dylib','ControlCenter18Modules.dylib','C18ConnectivityFive.dylib')]
            names.append(folder+'C18FourSettings.dylib')
            adapter=data[folder+'C18FourSettings.dylib'][1]
            for token in (b'C18PRootListController',b'C18PHeaderView',b'openDeveloper:',b'C18SettingsActions',b'C18LogListController',b'C18LogDetailController',b'savePreset:',b'importPreset:',b'showLogs:',b'UIDocumentPickerViewController',b'C18EnableFooter',b'tableFooterView'):
                assert token not in adapter,'old unwanted preference code included'
            for token in (b'C18EnableNativeListController',b'_identifierAtIndexPath:',b'preferenceSpecifierNamed:target:set:get:detail:cell:edit:'):
                assert token in adapter,'native list integration missing'
            helper=prefix+'usr/libexec/C18PowerHelper'
            helper_info,helper_content=data[helper]
            assert helper_info.isfile() and helper_info.mode==0o4755 and helper_info.uid==helper_info.gid==0
            names.append(helper)
            programs=[]
            for index,name in enumerate(names):
                content=data[name][1];assert struct.unpack_from('>II',content)==(0xcafebabe,2), name
                subtypes=[]
                for i in range(2):
                    cpu,sub,offset,size,align=struct.unpack_from('>5I',content,8+i*20)
                    assert cpu==0x100000c and sub in (0,0x80000002) and offset+size<=len(content)
                    assert struct.unpack_from('<3I',content,offset)==(0xfeedfacf,cpu,sub)
                    if name==folder+"C18ConnectivityFive.dylib":
                        part=content[offset:offset+size]
                        for token in (b"C18GlassView", b"C18GlassRefreshModules", b"ControlCenterModuleBackground", b"C18SliderColorLease", b"_finishSourceMenu", b"previewForHighlightingMenuWithConfiguration:", b"previewForDismissingMenuWithConfiguration:", b"followTransitionBounds:radius:", b"C18Symbols27Install", b"Symbols27", b"dataWithContentsOfFile:options:", b"imageByApplyingSymbolConfiguration:", b"isSymbolImage", b"C18IOS27ExperienceInstall", b"C18PageControl", b"SBFFluidBehaviorSettings", b"C18Exp27StretchState", b"addAnimationsToBatch:forState:"):
                            assert token in part, (name, sub, token)
                    subtypes.append(sub)
                assert set(subtypes)=={0,0x80000002}, name
                out=Path(temporary)/f'{arch}-{index}.dylib';out.write_bytes(content)
                subprocess.run(['codesign','--verify','--strict','--all-architectures','--verbose=2',str(out)],check=True)
                if name==helper:
                    entitlements=subprocess.run(['codesign','-d','--entitlements',':-',str(out)],check=True,capture_output=True).stdout
                    actual=plistlib.loads(entitlements)
                    expected=plistlib.loads((ROOT/'Resources/C18PowerHelper.entitlements').read_bytes())
                    assert all(actual.get(k)==v for k,v in expected.items()), 'Missing power helper entitlement'
                programs.append({'name':name,'sha256':hashlib.sha256(content).hexdigest(),'subtypes':[hex(n) for n in subtypes],'codesign_strict_all_architectures':True})
            report={'file':path.name,'bytes':len(raw),'sha256':hashlib.sha256(raw).hexdigest(),'arch':arch,'programs':programs,'retained_modules':retained,'enable_only_settings':settings,'sileo_icon':icon_report,'device_tested':False}
            reports.append(report)
            print('FINAL_PACKAGE_VERIFIED',json.dumps(report),flush=True)
    (ROOT/'build/package-validation.json').write_text(json.dumps(reports,indent=2)+'\n')
    (ROOT/'build/retained-seven-validation.json').write_text(json.dumps([{'arch':r['arch'],**r['retained_modules']} for r in reports],indent=2)+'\n')

if __name__=='__main__':verify()
