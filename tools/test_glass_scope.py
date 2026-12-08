#!/usr/bin/env python3
"""Source-level scope and reversible-state guards; not device rendering proof."""
from pathlib import Path
root=Path(__file__).resolve().parents[1]
host=(root/'C18GlassHost.m').read_text(); art=(root/'C18GlassArtwork.inc').read_text()
view=(root/'C18GlassView.m').read_text(); gaussian=(root/'C18GaussianBackdrop.h').read_text()
# A native backdrop belongs only to each module plate and has a safe Light fallback.
assert 'C18CreateGaussianBackdrop()' in view and 'insertSublayer:_gaussianLayer above:_material.layer' in view
assert 'C18LayoutGaussianBackdrop(_gaussianLayer,body,radius);' in view
assert 'C18LayoutGaussianBackdrop' in gaussian and 'layer.filters=@[filter]' in gaussian
assert 'inputRadius' in gaussian and 'inputNormalizeEdges' in gaussian
assert 'Always keep the existing UIKit Light material if this is unavailable.' in gaussian
assert 'full-screen' in view and 'No foreground-content' in view
# Suppress only the editor's dedicated paint child; accessory views/gestures untouched.
edit=host.split('static void C18GlassUpdateEditBorder(',1)[1].split('static void C18GlassInstallEditBorders(',1)[0]
assert 'C18GlassSuppressSurface(C18GlassIvar(view,"_border"),active)' in edit
for forbidden in ('_closeBox','_resizeHandle','gestureRecognizers','userInteractionEnabled='):
    assert forbidden not in edit,forbidden
# Artwork tint is scoped to the real empty-art placeholder, never the real image or card.
assert 'C18GlassInstallArtwork();' in host
assert 'C18GlassRestoreAllArtwork();' in host
assert 'C18GlassIs(media,"C18NowPlayingView")' in art
assert 'SEL imageSelector=sel_registerName("artworkImage")' in art
assert 'C18HookCanInstall(object_getClass(artwork),imageSelector,"@",@[])' in art
assert 'id image=imageKnown ? C18FiveObject(artwork,imageSelector) : nil;' in art
assert 'imageKnown && !image' in art and '!placeholder.hidden' in art
assert '[placeholder isKindOfClass:UIView.class]' in art.split('BOOL active=',1)[1].split(';',1)[0]
assert 'C18GlassIvar(media,"_np15Placeholder")' not in art
assert 'colorWithWhite:0.50 alpha:0.35' in art
assert 'placeholder.layer.compositingFilter=nil;' in art
assert 'if ([_surface.backgroundColor isEqual:_appliedColor])' in art
assert 'if (_removedCompositing && !_surface.layer.compositingFilter)' in art
assert 'if (state.removedCompositing) placeholder.layer.compositingFilter=nil;' in art
assert 'state.removedCompositing=[state.originalCompositing isEqual:@"plusL"]' in art
assert 'captureNativeChanges' in art
assert 'C18GlassArtworkNativeDepth(media)' in art
for method,end in (('static void C18GlassArtworkTune(', 'static void C18GlassArtworkChanged('),
                   ('static void C18GlassArtworkChanged(', 'static void C18GlassInstallArtwork(')):
    body=art.split(method,1)[1].split(end,1)[0]
    assert body.index('C18GlassRestoreArtwork(media);') < body.index('C18GlassBeginArtworkNativeCall(media);')
    assert '@try' in body and '@finally' in body
    assert 'if (C18GlassEndArtworkNativeCall(media)) C18GlassUpdateArtwork(media);' in body
assert 'C18GlassRestoreArtwork(media);' in art
assert 'C18GlassUpdateArtwork(media);' in art
assert 'C18HookCanInstall(cls,sel,"v",@[])' in art
print('GLASS_SCOPE_ARTWORK_REVERSIBLE_GUARDS_OK (source inspection; not iOS visual proof)')
