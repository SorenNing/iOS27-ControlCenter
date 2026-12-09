#!/usr/bin/env python3
"""Source-level scope and reversible-state guards; not device rendering proof."""
from pathlib import Path
root=Path(__file__).resolve().parents[1]
host=(root/'C27GlassHost.m').read_text(); art=(root/'C27GlassArtwork.inc').read_text()
view=(root/'C27GlassView.m').read_text(); gaussian=(root/'C27GaussianBackdrop.h').read_text()
# A native backdrop belongs only to each module plate and has a safe Light fallback.
assert 'C27CreateGaussianBackdrop()' in view and 'insertSublayer:_gaussianLayer above:_material.layer' in view
assert 'C27LayoutGaussianBackdrop(_gaussianLayer,body,radius);' in view
assert 'C27LayoutGaussianBackdrop' in gaussian and 'layer.filters=@[filter]' in gaussian
assert 'inputRadius' in gaussian and 'inputNormalizeEdges' in gaussian
assert 'Always keep the existing UIKit Light material if this is unavailable.' in gaussian
assert 'full-screen' in view and 'No foreground-content' in view
# Suppress only the editor's dedicated paint child; accessory views/gestures untouched.
edit=host.split('static void C27GlassUpdateEditBorder(',1)[1].split('static void C27GlassInstallEditBorders(',1)[0]
assert 'C27GlassSuppressSurface(C27GlassIvar(view,"_border"),active)' in edit
for forbidden in ('_closeBox','_resizeHandle','gestureRecognizers','userInteractionEnabled='):
    assert forbidden not in edit,forbidden
# Artwork tint is scoped to the real empty-art placeholder, never the real image or card.
assert 'C27GlassInstallArtwork();' in host
assert 'C27GlassRestoreAllArtwork();' in host
assert 'C27GlassIs(media,"C27NowPlayingView")' in art
assert 'SEL imageSelector=sel_registerName("artworkImage")' in art
assert 'C27HookCanInstall(object_getClass(artwork),imageSelector,"@",@[])' in art
assert 'id image=imageKnown ? C27FiveObject(artwork,imageSelector) : nil;' in art
assert 'imageKnown && !image' in art and '!placeholder.hidden' in art
assert '[placeholder isKindOfClass:UIView.class]' in art.split('BOOL active=',1)[1].split(';',1)[0]
assert 'C27GlassIvar(media,"_np15Placeholder")' not in art
assert 'colorWithWhite:0.50 alpha:0.35' in art
assert 'placeholder.layer.compositingFilter=nil;' in art
assert 'if ([_surface.backgroundColor isEqual:_appliedColor])' in art
assert 'if (_removedCompositing && !_surface.layer.compositingFilter)' in art
assert 'if (state.removedCompositing) placeholder.layer.compositingFilter=nil;' in art
assert 'state.removedCompositing=[state.originalCompositing isEqual:@"plusL"]' in art
assert 'captureNativeChanges' in art
assert 'C27GlassArtworkNativeDepth(media)' in art
for method,end in (('static void C27GlassArtworkTune(', 'static void C27GlassArtworkChanged('),
                   ('static void C27GlassArtworkChanged(', 'static void C27GlassInstallArtwork(')):
    body=art.split(method,1)[1].split(end,1)[0]
    assert body.index('C27GlassRestoreArtwork(media);') < body.index('C27GlassBeginArtworkNativeCall(media);')
    assert '@try' in body and '@finally' in body
    assert 'if (C27GlassEndArtworkNativeCall(media)) C27GlassUpdateArtwork(media);' in body
assert 'C27GlassRestoreArtwork(media);' in art
assert 'C27GlassUpdateArtwork(media);' in art
assert 'C27HookCanInstall(cls,sel,"v",@[])' in art
print('GLASS_SCOPE_ARTWORK_REVERSIBLE_GUARDS_OK (source inspection; not iOS visual proof)')
