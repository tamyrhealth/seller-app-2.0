const KEYBOARD_MIN_SHRINK_PX = 120;

export function isTextEntryTarget(el: EventTarget | null): boolean {
  if (!(el instanceof HTMLElement)) return false;
  if (el.isContentEditable) return true;
  const tag = el.tagName;
  return tag === 'INPUT' || tag === 'TEXTAREA' || tag === 'SELECT';
}

export function isMobileLayout(width: number): boolean {
  return width < 1024;
}

export function isKeyboardOpen(input: {
  baselineHeight: number;
  visualHeight: number;
  visualOffsetTop: number;
  focused: boolean;
  mobile: boolean;
}): boolean {
  if (!input.mobile || !input.focused) return false;
  const shrink = input.baselineHeight - input.visualHeight;
  return shrink >= KEYBOARD_MIN_SHRINK_PX || input.visualOffsetTop >= 80;
}

export function nextBaselineHeight(input: {
  currentBaseline: number;
  visualHeight: number;
  focused: boolean;
}): number {
  if (input.focused) return input.currentBaseline;
  if (input.visualHeight <= 0) return input.currentBaseline;
  if (input.currentBaseline <= 0) return input.visualHeight;
  if (Math.abs(input.visualHeight - input.currentBaseline) >= 80) return input.visualHeight;
  return Math.max(input.currentBaseline, input.visualHeight);
}

export function nearestScrollParent(el: HTMLElement | null): HTMLElement | null {
  let node: HTMLElement | null = el?.parentElement || null;
  while (node && node !== document.body) {
    const style = window.getComputedStyle(node);
    const overflowY = style.overflowY;
    if ((overflowY === 'auto' || overflowY === 'scroll') && node.scrollHeight > node.clientHeight + 4) {
      return node;
    }
    node = node.parentElement;
  }
  return null;
}

export function scrollDeltaToReveal(
  rect: { top: number; bottom: number },
  viewport: { top: number; bottom: number },
  marginTop: number,
  marginBottom: number
): number {
  if (rect.top < viewport.top + marginTop) return rect.top - (viewport.top + marginTop);
  if (rect.bottom > viewport.bottom - marginBottom) return rect.bottom - (viewport.bottom - marginBottom);
  return 0;
}
