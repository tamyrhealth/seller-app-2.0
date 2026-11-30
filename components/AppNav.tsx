'use client';

import { useEffect, useState } from 'react';
import Link from 'next/link';
import { usePathname } from 'next/navigation';
import { useAuth } from '@/lib/auth';
import { useTranslation } from '@/lib/i18n';
import { NavIcon } from '@/lib/appNavIcons';

export type AppNavItem = {
  href: string;
  label: string;
  icon?: string;
  tone?: 'primary' | 'success' | 'neutral';
};

export type AppNavGroup = {
  id: string;
  label: string;
  items: AppNavItem[];
};

function flatten(groups: AppNavGroup[], items: AppNavItem[]) {
  if (groups.length) return groups.flatMap((g) => g.items);
  return items;
}

function isActivePath(pathname: string, href: string, all: AppNavItem[]) {
  if (pathname === href) return true;
  if (!pathname.startsWith(`${href}/`)) return false;
  return !all.some(
    (item) => item.href !== href && item.href.startsWith(`${href}/`) && (pathname === item.href || pathname.startsWith(`${item.href}/`))
  );
}

function currentLabel(pathname: string, all: AppNavItem[]) {
  const hit = [...all].sort((a, b) => b.href.length - a.href.length).find((item) => pathname === item.href || pathname.startsWith(`${item.href}/`));
  return hit?.label ?? '';
}

export default function AppNav({
  items = [],
  groups = [],
  bottomItems,
  showLang = true,
}: {
  items?: AppNavItem[];
  groups?: AppNavGroup[];
  bottomItems?: AppNavItem[];
  showLang?: boolean;
}) {
  const pathname = usePathname() || '/';
  const { signOut, profile } = useAuth();
  const { lang, setLang, t } = useTranslation();
  const [open, setOpen] = useState(false);
  const [collapsed, setCollapsed] = useState(() => {
    if (typeof window === 'undefined') return false;
    try {
      return localStorage.getItem('app-sidebar-collapsed') === '1';
    } catch {
      return false;
    }
  });
  const all = flatten(groups, items);
  const mobileBottom = (bottomItems && bottomItems.length ? bottomItems : all.slice(0, 4)).slice(0, 4);

  useEffect(() => {
    if (open) document.documentElement.setAttribute('data-nav-open', '1');
    else document.documentElement.removeAttribute('data-nav-open');
    return () => document.documentElement.removeAttribute('data-nav-open');
  }, [open]);

  useEffect(() => {
    document.documentElement.classList.toggle('app-sidebar-collapsed', collapsed);
    try {
      localStorage.setItem('app-sidebar-collapsed', collapsed ? '1' : '0');
    } catch {
      /* ignore */
    }
  }, [collapsed]);

  useEffect(() => {
    if (!open) return;
    const prev = document.body.style.overflow;
    document.body.style.overflow = 'hidden';
    const onKey = (e: KeyboardEvent) => {
      if (e.key === 'Escape') setOpen(false);
    };
    window.addEventListener('keydown', onKey);
    return () => {
      document.body.style.overflow = prev;
      window.removeEventListener('keydown', onKey);
    };
  }, [open]);

  const title = currentLabel(pathname, all) || t('nav.menu');
  const roleLabel =
    profile?.role === 'admin' ? t('nav.roleAdmin') : profile?.role === 'manager' ? t('nav.roleManager') : t('nav.roleSeller');

  const langSwitch = (
    <div className="flex shrink-0 overflow-hidden rounded-full border border-[var(--app-border)] bg-white text-[11px] font-medium">
      <button
        type="button"
        onClick={() => setLang('kz')}
        className={`min-h-11 min-w-11 px-2.5 ${lang === 'kz' ? 'bg-[var(--app-accent)] text-white' : 'text-[var(--app-muted)]'}`}
      >
        KZ
      </button>
      <button
        type="button"
        onClick={() => setLang('ru')}
        className={`min-h-11 min-w-11 border-l border-[var(--app-border)] px-2.5 ${lang === 'ru' ? 'bg-[var(--app-accent)] text-white' : 'text-[var(--app-muted)]'}`}
      >
        RU
      </button>
    </div>
  );

  function linkClass(active: boolean) {
    return active
      ? 'bg-[var(--app-accent-soft)] text-[var(--app-accent)]'
      : 'text-[var(--app-text)] hover:bg-[var(--app-surface-2)]';
  }

  const navLists = (
    <div className="min-h-0 flex-1 overflow-y-auto overscroll-contain px-2 py-3">
      {(groups.length ? groups : [{ id: 'all', label: '', items: all }]).map((group) => (
        <div key={group.id} className="mb-4">
          {group.label ? (
            <p className="app-nav-section mb-1 px-2 text-[10px] font-semibold uppercase tracking-[0.08em] text-[var(--app-muted)]">
              {group.label}
            </p>
          ) : null}
          <ul className="flex flex-col gap-0.5">
            {group.items.map((item) => {
              const active = isActivePath(pathname, item.href, all);
              return (
                <li key={item.href}>
                  <Link
                    href={item.href}
                    onClick={() => setOpen(false)}
                    title={item.label}
                    className={`flex min-h-11 items-center gap-2.5 rounded-lg px-2.5 text-sm font-medium ${linkClass(active)}`}
                  >
                    <span className="inline-flex h-5 w-5 shrink-0 items-center justify-center">
                      <NavIcon name={item.icon || 'list'} />
                    </span>
                    <span className="app-nav-label truncate">{item.label}</span>
                  </Link>
                </li>
              );
            })}
          </ul>
        </div>
      ))}
    </div>
  );

  const footer = (
    <div className="border-t border-[var(--app-border)] px-3 py-3 pb-safe-nav">
      <p className="app-nav-label truncate text-sm font-medium text-[var(--app-text)]">{profile?.display_name || roleLabel}</p>
      <p className="app-nav-label mb-2 text-xs text-[var(--app-muted)]">{roleLabel}</p>
      <div className="flex items-center justify-between gap-2">
        {showLang ? langSwitch : <span />}
        <button
          type="button"
          data-nav-logout
          onClick={() => {
            setOpen(false);
            void signOut();
          }}
          className="min-h-11 rounded-lg px-2.5 py-2 text-xs font-medium text-red-700 hover:bg-red-50"
        >
          {t('nav.logout')}
        </button>
      </div>
    </div>
  );

  return (
    <>
      <aside className="app-sidebar hidden lg:flex">
        <div className="flex h-14 items-center justify-between gap-2 border-b border-[var(--app-border)] px-3">
          <span className="app-nav-label truncate text-sm font-semibold text-[var(--app-text)]">{t('nav.appName')}</span>
          <button
            type="button"
            className="inline-flex h-8 w-8 items-center justify-center rounded-lg text-[var(--app-muted)] hover:bg-[var(--app-surface-2)]"
            aria-label={collapsed ? t('nav.expand') : t('nav.collapse')}
            onClick={() => setCollapsed((v) => !v)}
          >
            <NavIcon name={collapsed ? 'list' : 'close'} className="h-4 w-4" />
          </button>
        </div>
        {navLists}
        {footer}
      </aside>

      <header className="app-nav-mobile lg:hidden sticky top-0 z-40 border-b border-[var(--app-border)] bg-[var(--app-surface)] pt-[env(safe-area-inset-top)]">
        <div className="flex h-12 items-center gap-2 px-3">
          <button
            type="button"
            data-nav-menu
            className="inline-flex h-10 w-10 items-center justify-center rounded-lg bg-[var(--app-surface-2)] text-[var(--app-text)]"
            aria-expanded={open}
            aria-label={open ? t('common.close') : t('nav.menu')}
            onClick={() => setOpen((v) => !v)}
          >
            <NavIcon name={open ? 'close' : 'menu'} className="h-5 w-5" />
          </button>
          <p className="min-w-0 flex-1 truncate text-sm font-semibold text-[var(--app-text)]">{title}</p>
          {showLang ? <div className="app-kbd-optional">{langSwitch}</div> : null}
        </div>
      </header>

      <div className={`lg:hidden fixed inset-0 z-50 ${open ? 'pointer-events-auto' : 'pointer-events-none'}`}>
        <button
          type="button"
          aria-label={t('common.close')}
          className={`absolute inset-0 bg-black/40 transition-opacity duration-200 ${open ? 'opacity-100' : 'opacity-0'}`}
          onClick={() => setOpen(false)}
        />
        <aside
          className={`absolute inset-y-0 left-0 flex w-[min(20rem,88vw)] flex-col bg-[var(--app-surface)] shadow-xl transition-transform duration-200 ease-out pt-[env(safe-area-inset-top)] ${
            open ? 'translate-x-0' : '-translate-x-full'
          }`}
        >
          <div className="flex items-center justify-between gap-2 border-b border-[var(--app-border)] px-3 py-3">
            <p className="text-sm font-semibold text-[var(--app-text)]">{t('nav.menu')}</p>
            <button type="button" className="min-h-11 min-w-11 rounded-lg px-2 text-sm text-[var(--app-muted)]" onClick={() => setOpen(false)}>
              {t('common.close')}
            </button>
          </div>
          {navLists}
          {footer}
        </aside>
      </div>

      <nav className="app-bottom-nav seller-nav-fab lg:hidden">
        {mobileBottom.map((item) => {
          const active = isActivePath(pathname, item.href, all);
          return (
            <Link
              key={item.href}
              href={item.href}
              className={`flex min-h-[44px] min-w-0 flex-1 flex-col items-center justify-center gap-0.5 px-1 text-[10px] font-medium ${
                active ? 'text-[var(--app-accent)]' : 'text-[var(--app-muted)]'
              }`}
            >
              <NavIcon name={item.icon || 'list'} className="h-5 w-5" />
              <span className="max-w-full truncate">{item.label}</span>
            </Link>
          );
        })}
        <button
          type="button"
          onClick={() => setOpen(true)}
          className="flex min-h-[44px] min-w-0 flex-1 flex-col items-center justify-center gap-0.5 px-1 text-[10px] font-medium text-[var(--app-muted)]"
        >
          <NavIcon name="menu" className="h-5 w-5" />
          <span>{t('nav.menu')}</span>
        </button>
      </nav>
    </>
  );
}
