"""Archive/static checks and preset-format model. No iOS process is executed."""
from pathlib import Path
import json,plistlib,hashlib,re,copy
ROOT=Path(__file__).resolve().parents[1]

def verify_settings_entries(entries,prefix,require_adapter=False):
 old=prefix+'Library/PreferenceBundles/ControlCenter27Prefs.bundle'
 assert not any(n==old or n.startswith(old+'/') for n in entries),'old settings executable/assets returned'
 assert prefix+'Library/PreferenceLoader/Preferences/ControlCenter27.plist' not in entries,'old independent settings entry returned'
 for n,(info,content) in entries.items():
  if not content or not info.isfile():continue
  assert b'C27PRootListController' not in content,'old root-page class returned'
 if require_adapter:
  base=prefix+'Library/MobileSubstrate/DynamicLibraries/'
  assert entries[base+'ControlCenter27.dylib'][0].mode==0o755
  injection=plistlib.loads(entries[base+'ControlCenter27.plist'][1]);assert injection=={'Filter':{'Bundles':['com.apple.springboard','com.apple.Preferences','ru.yandex.mobile.music']}}
 return {'old_settings_bundle_and_entry_absent':True,'old_root_class_absent':True,'enable_only_adapter_required':require_adapter}

def main():
 from package import BASELINES,archive,deb_members
 bridge=(ROOT/'Settings/C27SettingsBridge.m').read_text()
 control=(ROOT/'Settings/C27EnableControl.m').read_text()
 assert bridge.count('preferenceSpecifierNamed:@"启用插件"')==1
 assert bridge.count('[state.group setProperty:@"打开插件并注销，即可看到新的iOS 27.3液态玻璃控制中心。" forKey:@"footerText"];')==1
 assert '打开插件并注销，即可看到新的控制中心。' not in bridge
 for token in ('tableFooterView','C27EnableFooter','UISwitch new','UITableView alloc','cornerRadius','addSubview:','dispatch_after','viewDidLayoutSubviews'):
  assert token not in bridge,token
 for token in ('objc_allocateClassPair','C27EnableNativeListController','object_setClass','C27NativeSpecifiers','C27NativeOwnedSection','class_getMethodImplementation(gPSListClass,cmd)','_identifierAtIndexPath:','_isModulesSectionAtIndexPath:','cell:6 edit:Nil'):
  assert token in bridge,token
 callback=bridge.split('static void C27NativeImageAdded(',1)[1].split('__attribute__',1)[0]
 assert 'C27NativeInstall();' in callback and 'dispatch_async' not in callback
 assert 'state.published=result' in bridge and 'object_setIvar(host,ivar,result)' in bridge
 assert bridge.count('[result insertObject:state.toggle atIndex:0];')==1
 assert bridge.count('[result insertObject:state.group atIndex:0];')==1
 assert 'void C27NativeSettingsInitialize(void)' in bridge
 for token in ('specifierAtIndexPath:', 'CCUISettingsListCell', 'propertyForKey:@"cellClass"', 'C27NativeSafeIdentifier', 'identifiers.count'):
  assert token in bridge,token
 identifier=bridge.split('static id C27NativeIdentifier(',1)[1].split('static void C27NativeSelection(',1)[0]
 assert 'C27NativeOriginal' not in identifier
 assert 'return C27NativeSafeIdentifier(host,path);' in identifier
 for token in ('savePreset','importPreset','showLogs','UIDocumentPicker','C27LogListController','C27LogDetailController','UIActivityViewController','setButtonAction','C27FourButton'):
  assert token not in bridge+control,token
 for old in ('C27SettingsActions.h','C27SettingsActions.m'):
  assert not(ROOT/'Settings'/old).exists()
 assert 'CFSTR("Enabled")' in control
 assert 'com.ning.ios27.controlcenter27/prefs' in control
 for arch,prefix,digest in BASELINES:
  raw=(ROOT/f'Vendor/baseline-{arch}.deb').read_bytes()
  assert hashlib.sha256(raw).hexdigest()==digest
  members=deb_members(raw);data=archive(next(v for k,v in members.items() if k.startswith('data.tar')))
  verify_settings_entries(data,prefix)
 print('ENABLE_ONLY_CHECKS_OK: one switch, preset/log code deleted, original root page absent; not runtime proof')
if __name__=='__main__':main()
