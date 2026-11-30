import { draftChoiceHints } from '@/lib/assistant/invoiceResolve';
import type { ResolveResult } from '@/lib/assistant/orderDraftTypes';

export function remarksPhrase(n: number): string {
  const n10 = n % 10;
  const n100 = n % 100;
  if (n100 >= 11 && n100 <= 14) return `${n} замечаний`;
  if (n10 === 1) return `${n} замечание`;
  if (n10 >= 2 && n10 <= 4) return `${n} замечания`;
  return `${n} замечаний`;
}

export function buildDraftChatMessage(result: ResolveResult): string {
  const issues = [...result.errors, ...result.warnings];
  const n = issues.length;
  if (n === 0) {
    return 'Накладная распознана. Проверьте карточку заказа.';
  }
  const listed = issues.map((issue) => `• ${issue.message}`).join('\n');
  const hints = draftChoiceHints(issues);
  const extra = hints.length ? `\n${hints.join('. ')}.` : '';
  return `Накладная распознана. Найдены ${remarksPhrase(n)}:\n${listed}\nИсправьте их в карточке заказа.${extra}`;
}
