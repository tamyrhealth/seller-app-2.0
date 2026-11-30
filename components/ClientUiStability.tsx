'use client';

import { useEffect, useRef } from 'react';
import { usePathname } from 'next/navigation';
import { useAuth } from '@/lib/auth';
import { sessionScrollStore } from '@/lib/uiStorage';
import {
  isKeyboardOpen,
  isMobileLayout,
  isTextEntryTarget,
  nearestScrollParent,
  nextBaselineHeight,
  scrollDeltaToReveal,
} from '@/lib/keyboardViewport';

function scrollKey(userId: string, path: string) {
  return `tamyr.scroll.v1.${userId}.${path}`;
}

function readScroll(userId: string, path: string): number | null {
  const raw = sessionScrollStore()?.getItem(scrollKey(userId, path));
  if (!raw) return null;
  const y = Number(raw);
  return Number.isFinite(y) ? y : null;
}

function writeScroll(userId: string, path: string, y: number) {
  sessionScrollStore()?.setItem(scrollKey(userId, path), String(Math.max(0, Math.round(y))));
}

export default function ClientUiStability() {
  const pathname = usePathname() || '/';
  const { profile } = useAuth();
  const userId = profile?.id;
  const skipRestoreRef = useRef(false);

  useEffect(() => {
    if (typeof window === 'undefined' || !('scrollRestoration' in window.history)) return;
    window.history.scrollRestoration = 'auto';
  }, []);

  useEffect(() => {
    const root = document.documentElement;
    let baseline = window.visualViewport?.height || window.innerHeight;
    let revealTimer = 0;

    const revealFocused = () => {
      const el = document.activeElement;
      if (!isTextEntryTarget(el) || !(el instanceof HTMLElement)) return;
      const vv = window.visualViewport;
      const top = vv?.offsetTop ?? 0;
      const height = vv?.height ?? window.innerHeight;
      const delta = scrollDeltaToReveal(
        el.getBoundingClientRect(),
        { top, bottom: top + height },
        56,
        16
      );
      if (Math.abs(delta) < 2) return;
      if (document.documentElement.getAttribute('data-form-sheet') === '1') return;
      const scroller = nearestScrollParent(el);
      if (scroller) scroller.scrollTop += delta;
      else window.scrollBy(0, delta);
    };

    const sync = () => {
      const vv = window.visualViewport;
      const height = vv?.height ?? window.innerHeight;
      const top = vv?.offsetTop ?? 0;
      const focused = isTextEntryTarget(document.activeElement);
      const mobile = isMobileLayout(window.innerWidth);
      baseline = nextBaselineHeight({ currentBaseline: baseline, visualHeight: height, focused });
      const open = isKeyboardOpen({
        baselineHeight: baseline,
        visualHeight: height,
        visualOffsetTop: top,
        focused,
        mobile,
      });
      root.style.setProperty('--app-vvh', `${Math.round(height)}px`);
      root.style.setProperty('--app-vv-top', `${Math.round(top)}px`);
      root.style.setProperty('--app-kb-inset', `${open ? Math.max(0, Math.round(baseline - height)) : 0}px`);
      if (open) root.setAttribute('data-keyboard-open', '1');
      else root.removeAttribute('data-keyboard-open');
      if (open) {
        window.clearTimeout(revealTimer);
        revealTimer = window.setTimeout(revealFocused, 60);
      }
    };
    sync();
    window.visualViewport?.addEventListener('resize', sync);
    window.visualViewport?.addEventListener('scroll', sync);
    window.addEventListener('resize', sync);
    const onFocusOut = () => {
      window.setTimeout(sync, 80);
    };
    window.addEventListener('focusin', sync);
    window.addEventListener('focusout', onFocusOut);
    return () => {
      window.clearTimeout(revealTimer);
      window.visualViewport?.removeEventListener('resize', sync);
      window.visualViewport?.removeEventListener('scroll', sync);
      window.removeEventListener('resize', sync);
      window.removeEventListener('focusin', sync);
      window.removeEventListener('focusout', onFocusOut);
      root.removeAttribute('data-keyboard-open');
    };
  }, []);

  useEffect(() => {
    const onPop = () => {
      skipRestoreRef.current = true;
    };
    window.addEventListener('popstate', onPop);
    return () => window.removeEventListener('popstate', onPop);
  }, []);

  useEffect(() => {
    if (!userId) return;
    if (skipRestoreRef.current) {
      skipRestoreRef.current = false;
      return;
    }
    const saved = readScroll(userId, pathname);
    const restore = () => {
      if (saved == null) return;
      if (document.querySelector('.app-shell-chat')) return;
      window.scrollTo(0, saved);
      document.querySelectorAll<HTMLElement>('[data-scroll-persist]').forEach((el) => {
        const id = el.getAttribute('data-scroll-persist');
        if (!id) return;
        const inner = sessionScrollStore()?.getItem(`${scrollKey(userId, pathname)}:${id}`);
        if (inner) el.scrollTop = Number(inner) || 0;
      });
    };
    const raf = window.requestAnimationFrame(restore);
    const t = window.setTimeout(restore, 50);
    return () => {
      window.cancelAnimationFrame(raf);
      window.clearTimeout(t);
    };
  }, [pathname, userId]);

  useEffect(() => {
    if (!userId) return;
    const persist = () => {
      writeScroll(userId, pathname, window.scrollY || window.pageYOffset || 0);
      document.querySelectorAll<HTMLElement>('[data-scroll-persist]').forEach((el) => {
        const id = el.getAttribute('data-scroll-persist');
        if (!id) return;
        sessionScrollStore()?.setItem(`${scrollKey(userId, pathname)}:${id}`, String(el.scrollTop || 0));
      });
    };
    const onVis = () => {
      if (document.visibilityState === 'hidden') persist();
    };
    window.addEventListener('scroll', persist, { passive: true });
    document.addEventListener('visibilitychange', onVis);
    window.addEventListener('pagehide', persist);
    return () => {
      persist();
      window.removeEventListener('scroll', persist);
      document.removeEventListener('visibilitychange', onVis);
      window.removeEventListener('pagehide', persist);
    };
  }, [userId, pathname]);

  return null;
}
