'use client';

import { useEffect, useRef, type ReactNode } from 'react';
import { createPortal } from 'react-dom';
import { isTextEntryTarget, nearestScrollParent, scrollDeltaToReveal } from '@/lib/keyboardViewport';

type Props = {
  title: string;
  onClose: () => void;
  footer?: ReactNode;
  children: ReactNode;
};

export default function MobileFormSheet({ title, onClose, footer, children }: Props) {
  const scrollerRef = useRef<HTMLDivElement | null>(null);

  useEffect(() => {
    const root = document.documentElement;
    root.setAttribute('data-form-sheet', '1');
    const prev = document.body.style.overflow;
    document.body.style.overflow = 'hidden';
    return () => {
      root.removeAttribute('data-form-sheet');
      document.body.style.overflow = prev;
    };
  }, []);

  useEffect(() => {
    const reveal = () => {
      const el = document.activeElement;
      if (!isTextEntryTarget(el) || !(el instanceof HTMLElement)) return;
      const scroller = scrollerRef.current || nearestScrollParent(el);
      if (!scroller || !scroller.contains(el)) return;
      const vv = window.visualViewport;
      const top = vv?.offsetTop ?? 0;
      const height = vv?.height ?? window.innerHeight;
      const footerH = scroller.parentElement?.querySelector('[data-mobile-form-sheet-footer]')?.getBoundingClientRect().height || 0;
      const delta = scrollDeltaToReveal(el.getBoundingClientRect(), { top, bottom: top + height }, 52, Math.max(16, footerH + 8));
      if (Math.abs(delta) < 2) return;
      scroller.scrollTop += delta;
    };
    const onFocus = () => window.setTimeout(reveal, 50);
    window.addEventListener('focusin', onFocus);
    window.visualViewport?.addEventListener('resize', reveal);
    window.visualViewport?.addEventListener('scroll', reveal);
    return () => {
      window.removeEventListener('focusin', onFocus);
      window.visualViewport?.removeEventListener('resize', reveal);
      window.visualViewport?.removeEventListener('scroll', reveal);
    };
  }, []);

  useEffect(() => {
    const onKey = (e: KeyboardEvent) => {
      if (e.key === 'Escape') onClose();
    };
    window.addEventListener('keydown', onKey);
    return () => window.removeEventListener('keydown', onKey);
  }, [onClose]);

  if (typeof document === 'undefined') return null;

  return createPortal(
    <div
      className="mobile-form-sheet"
      role="dialog"
      aria-modal="true"
      aria-label={title}
      data-mobile-form-sheet
    >
      <header className="mobile-form-sheet-bar">
        <p className="min-w-0 flex-1 truncate text-sm font-semibold text-gray-900">{title}</p>
        <button type="button" className="shrink-0 rounded-lg px-2 py-1.5 text-sm text-blue-800" onClick={onClose}>
          Закрыть
        </button>
      </header>
      <div ref={scrollerRef} className="mobile-form-sheet-body" data-mobile-form-sheet-body>
        {children}
      </div>
      {footer ? (
        <div className="mobile-form-sheet-footer" data-mobile-form-sheet-footer>
          {footer}
        </div>
      ) : null}
    </div>,
    document.body
  );
}
