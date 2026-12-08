#!/usr/bin/env python3
"""Options source-contract + reference-state regressions; not UIKit/device proof.

Run: python3 tools/test_glass_options.py
No generated files, compiler output, dependencies or project mutations.
"""
from pathlib import Path
import re
import unittest

ROOT = Path(__file__).resolve().parents[1]
SOURCE = (ROOT / 'C18GlassOptions.inc').read_text()
HOST = (ROOT / 'C18GlassHost.m').read_text()


def section(start, end):
    return SOURCE.split(start, 1)[1].split(end, 1)[0]


class SourceContracts(unittest.TestCase):
    def test_loaded_local_roots_only(self):
        self.assertIn('vc.viewIfLoaded', SOURCE)
        self.assertIn('[content isDescendantOfView:owner]', SOURCE)
        self.assertIn('[holder isDescendantOfView:owner]', SOURCE)
        self.assertNotRegex(SOURCE, r'\b(?:UIApplication|keyWindow|allWindows|connectedScenes)\b')
        self.assertNotRegex(SOURCE, r'\bvc\.view\b|\bloadView\b')

    def test_round_radius_is_finite(self):
        self.assertIn('!isfinite(v.layer.cornerRadius)', SOURCE)
        self.assertIn('C18GlassFiniteRect(v.bounds)', SOURCE)

    def test_hidden_selected_ancestors_checked_to_scope(self):
        available = section('static BOOL C18OptionAvailable(', 'static BOOL C18OptionEligible(')
        for guard in ('!root || !scope', '[v isDescendantOfView:root]',
                      'C18GlassVisibleInModule(root,scope)', 'p.hidden',
                      '((UIControl *)p).selected', 'if (p==scope) return YES;'):
            self.assertIn(guard, available)

    def test_preserve_foreign_appearance_and_interaction(self):
        self.assertIn('[_surface.backgroundColor isEqual:UIColor.clearColor]', SOURCE)
        self.assertIn('_saved=nil;', SOURCE)
        for prop in ('tintColor', 'alpha', 'hidden', 'userInteractionEnabled',
                     'selected', 'mask', 'contents', 'filters', 'compositingFilter'):
            self.assertNotRegex(SOURCE, rf'\.{prop}\s*=(?!=)')
        self.assertNotIn('removeGestureRecognizer', SOURCE)
        self.assertNotIn('removeTarget:', SOURCE)

    def test_foreign_bindings_not_detached_or_adopted(self):
        release = section('static void C18OptionRelease(', 'static void C18OptionPlate(')
        self.assertIn('objc_getAssociatedObject(lease.surface,&bindingKey)==b', release)
        self.assertIn('objc_getAssociatedObject(b,&c18OptionColorKey)==lease', release)
        plate = section('static void C18OptionPlate(', 'static void C18GlassWalkOptions(')
        self.assertLess(plate.index('if (old &&'), plate.index('C18GlassBind('))
        self.assertIn('lease.binding!=old', plate)

    def test_ready_callback_revalidates_before_native_mutation(self):
        callback = section('b.glass.readinessChanged=^(C18GlassView *g)', '\n    if (!material)')
        self.assertLess(callback.index('!C18OptionEligible(lease)'), callback.index('if (previous)'))
        self.assertIn('objc_getAssociatedObject(lease.surface,&bindingKey)!=lease.binding', callback)
        self.assertIn('if (!g.ready) [lease restore];', callback)
        self.assertIn('!lease.material && C18SliderDarkBase(lease.surface)', callback)

    def test_callback_installed_once_and_detach_restores(self):
        self.assertIn('if (!objc_getAssociatedObject(b,&c18OptionColorKey))', SOURCE)
        self.assertIn('b.restoreOwnedAppearance=^{ [lease restore]; };', SOURCE)
        detach = HOST.split('static void C18GlassDetach(', 1)[1].split('static void ', 1)[0]
        self.assertIn('b.restoreOwnedAppearance()', detach)
        self.assertIn('b.glass.readinessChanged=nil;', detach)
        for name in ('surface', 'root', 'scope', 'binding'):
            self.assertRegex(SOURCE, rf'@property\(nonatomic,weak\)[^;]+\*{name};')

    def test_material_tracks_own_mask_and_blocks_generic_rebind(self):
        self.assertIn('(b.ownsMask && v.layer.mask==b.blank)', SOURCE)
        self.assertIn('if (material) [seen addObject:v];', SOURCE)
        self.assertIn('C18GlassBind(v,scope,material,!material', SOURCE)

    def test_unseen_local_anchors_explicitly_released(self):
        visitor = SOURCE.split('static void C18GlassVisitBrightnessOptions(', 1)[1]
        self.assertIn('for (UIView *v in previous.allObjects)', visitor)
        self.assertIn('if (![current containsObject:v])', visitor)
        self.assertIn('C18OptionRelease(lease);', visitor)
        self.assertIn('[NSHashTable weakObjectsHashTable]', visitor)
        self.assertIn('NSUInteger budget=1024;', SOURCE)

    def test_background_is_type_checked_and_paint_only(self):
        self.assertIn('if (![background isKindOfClass:UIView.class])', SOURCE)
        self.assertIn('[background class]==UIView.class', SOURCE)
        self.assertIn('v.interactions.count', SOURCE)
        self.assertIn('for (UIView *child in v.subviews) if (child!=lease.binding.glass) return NO;', SOURCE)

    def test_slider_subtree_is_leased_without_walking_glyphs(self):
        self.assertIn('C18SliderTrack(v,scope,seen); continue;', SOURCE)
        self.assertIn('[v isKindOfClass:UILabel.class]', SOURCE)
        self.assertIn('[v isKindOfClass:UIImageView.class]', SOURCE)
        self.assertIn('[v sendSubviewToBack:b.glass]', SOURCE)


class LeaseModel:
    """Explicit reference oracle for compare/restore, not execution of ObjC."""
    def __init__(self):
        self.color = 'dark'
        self.saved = None
        self.bound = True
        self.ours = True
        self.selected = False
        self.attached = True
        self.round = True

    def restore(self):
        if self.saved is not None and self.color == 'clear':
            self.color = self.saved
        self.saved = None

    def release(self):
        self.restore()
        if self.ours:
            self.bound = False

    def ready(self, ready):
        eligible = (self.attached and self.round and not self.selected and
                    (self.color == 'dark' or self.saved is not None and self.color == 'clear'))
        if not self.ours or not eligible:
            self.release()
        elif not ready:
            self.restore()
        elif self.color == 'dark':
            self.saved, self.color = self.color, 'clear'


class ReferenceTransitions(unittest.TestCase):
    def test_readiness_loss_restores_and_can_reacquire(self):
        m = LeaseModel()
        for _ in range(4):
            m.ready(True)
            self.assertEqual((m.color, m.saved), ('clear', 'dark'))
            m.ready(False)
            self.assertEqual((m.color, m.saved, m.bound), ('dark', None, True))

    def test_selected_between_bind_and_async_ready(self):
        m = LeaseModel()
        m.selected = True
        m.ready(True)
        self.assertEqual((m.color, m.bound), ('dark', False))

    def test_selected_while_our_color_is_cleared(self):
        m = LeaseModel()
        m.ready(True)
        m.selected = True
        m.ready(True)
        self.assertEqual((m.color, m.saved, m.bound), ('dark', None, False))

    def test_native_selected_color_is_not_overwritten(self):
        m = LeaseModel()
        m.ready(True)
        m.color, m.selected = 'red', True
        m.ready(True)
        m.release()
        self.assertEqual(m.color, 'red')

    def test_controller_detachment_and_shape_change_release(self):
        for attr in ('attached', 'round'):
            with self.subTest(attr=attr):
                m = LeaseModel()
                m.ready(True)
                setattr(m, attr, False)
                m.ready(True)
                self.assertEqual((m.color, m.bound), ('dark', False))

    def test_foreign_replacement_is_not_detached(self):
        m = LeaseModel()
        m.ready(True)
        m.ours, m.color = False, 'native-blue'
        m.ready(True)
        self.assertEqual((m.color, m.saved, m.bound), ('native-blue', None, True))

    def test_dismiss_and_repeated_release_are_idempotent(self):
        m = LeaseModel()
        m.ready(True)
        m.release()
        m.release()
        self.assertEqual((m.color, m.saved, m.bound), ('dark', None, False))


if __name__ == '__main__':
    unittest.main(verbosity=2)
