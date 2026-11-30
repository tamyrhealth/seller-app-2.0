'use client';

import Protected from '@/components/Protected';
import NavManager from '@/components/NavManager';
import AssistantChats from '@/components/AssistantChats';
import { useTranslation } from '@/lib/i18n';

export default function ManagerAssistantPage() {
  const { t } = useTranslation();
  return (
    <Protected role="manager">
      <div className="app-shell-chat min-h-0 overflow-hidden overflow-x-hidden flex flex-col bg-[var(--app-bg)] h-[var(--app-vvh,100dvh)]">
        <div className="shrink-0">
          <NavManager />
        </div>
        <div className="flex-1 min-h-0 overflow-hidden overflow-x-hidden px-2 py-1.5 md:px-4 md:py-3 flex flex-col gap-1.5 md:gap-2">
          <h1 className="hidden lg:block shrink-0 text-lg font-semibold text-[var(--app-text)]">{t('admin.assistant')}</h1>
          <div className="flex-1 min-h-0 overflow-hidden">
            <AssistantChats />
          </div>
        </div>
      </div>
    </Protected>
  );
}
