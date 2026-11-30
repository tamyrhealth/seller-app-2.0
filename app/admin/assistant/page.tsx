'use client';

import { useState } from 'react';
import Protected from '@/components/Protected';
import NavAdmin from '@/components/NavAdmin';
import AssistantChats from '@/components/AssistantChats';
import { useTranslation } from '@/lib/i18n';

export default function AdminAssistantPage() {
  const { t } = useTranslation();
  const [audit, setAudit] = useState(false);
  return (
    <Protected role="admin">
      <div className="app-shell-chat min-h-0 overflow-hidden overflow-x-hidden flex flex-col bg-[var(--app-bg)] h-[var(--app-vvh,100dvh)]">
        <div className="shrink-0">
          <NavAdmin />
        </div>
        <div className="flex-1 min-h-0 overflow-hidden overflow-x-hidden px-2 py-1.5 md:px-4 md:py-3 flex flex-col gap-1.5 md:gap-2">
          <div className="shrink-0 app-kbd-optional">
            <h1 className="hidden lg:block text-lg font-semibold text-[var(--app-text)]">{t('admin.assistant')}</h1>
            <div className="flex gap-1.5 lg:mt-2">
              <button
                type="button"
                onClick={() => setAudit(false)}
                className={`px-2.5 py-1.5 text-sm rounded-lg ${audit ? 'bg-white border border-[var(--app-border)]' : 'bg-[var(--app-accent)] text-white'}`}
              >
                {t('assistant.myChats')}
              </button>
              <button
                type="button"
                onClick={() => setAudit(true)}
                className={`px-2.5 py-1.5 text-sm rounded-lg ${audit ? 'bg-[var(--app-accent)] text-white' : 'bg-white border border-[var(--app-border)]'}`}
              >
                {t('assistant.audit')}
              </button>
            </div>
          </div>
          <div className="flex-1 min-h-0 overflow-hidden">
            <AssistantChats audit={audit} key={audit ? 'audit' : 'mine'} />
          </div>
        </div>
      </div>
    </Protected>
  );
}
