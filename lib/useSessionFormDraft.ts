'use client';

import { useEffect, useState } from 'react';
import { clearFormDraft, readFormDraft, writeFormDraft } from '@/lib/formDraftStorage';

export function useSessionFormDraft<T>(opts: {
  key: string | null;
  snapshot: T;
  isEmpty: (value: T) => boolean;
  apply: (saved: T) => void;
}) {
  const [hydrated, setHydrated] = useState(false);

  useEffect(() => {
    if (!opts.key) return;
    const saved = readFormDraft<T>(opts.key);
    if (saved && opts.isEmpty(opts.snapshot) && !opts.isEmpty(saved)) {
      opts.apply(saved);
    }
    setHydrated(true);
    // Restore once per form key; snapshot/apply captured at first hydrate.
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [opts.key]);

  const encoded = JSON.stringify(opts.snapshot);
  useEffect(() => {
    if (!opts.key || !hydrated) return;
    const current = JSON.parse(encoded) as T;
    if (opts.isEmpty(current)) clearFormDraft(opts.key);
    else writeFormDraft(opts.key, current);
    // isEmpty/apply are stable enough per form; avoid re-binding every parent render.
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [opts.key, encoded, hydrated]);
}
