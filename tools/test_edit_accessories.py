#!/usr/bin/env python3
"""Editor routing regression guards; not a UIKit device test."""
from pathlib import Path
r=Path(__file__).resolve().parents[1]
s=(r/'C18GlassHost.m').read_text()
loop=s.split('for (UIView *wrapper in modules)',1)[1].split('C18GlassVisitPanels(shell',1)[0]
media=loop.split('C18GlassIs(content,"C18NowPlayingView")',1)[1].split('NSUInteger budget=4096',1)[0]
assert media.count('C18GlassVisitEditAccessories(wrapper,shellRoot,seen);')==2
access=s.split('static void C18GlassVisitEditAccessories(',1)[1].split('// The Now Playing artwork',1)[0]
assert '"_closeBox","_resizeHandle"' in access
assert 'C18GlassWalk(accessory,module,NO,seen,0,&budget)' in access
assert '!effect.contentView.subviews.count' in access
assert '!effect.isAccessibilityElement' in access and '!effect.gestureRecognizers.count' in access
assert 'C18GlassVisibleInModule(effect,module)' in access
assert 'UIVisualEffectView.class' in access
for x in ('removeFromSuperview','setHidden:','userInteractionEnabled='):
    assert x not in access
uptime=s.split('static BOOL C18GlassVisitUptime(',1)[1].split('#include "C18GlassPanels.inc"',1)[0]
assert '[old isDescendantOfView:closeBox]' in uptime and '[old isDescendantOfView:resizeHandle]' in uptime
assert uptime.index('continue;')<uptime.index('C18GlassDetach(binding)')
# Verify call is before each special branch return rather than merely present.
for block in media.split('continue;')[:2]:
    assert 'C18GlassVisitEditAccessories(wrapper,shellRoot,seen);' in block
print('EDITOR_ACCESSORY_SPECIAL_BRANCHES_AND_EMPTY_EFFECT_GUARDS_OK (not device)')
