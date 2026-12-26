import type { Mark } from '../actions';

const SIGNS: Record<Mark, [string, string]> = { bold: ['**', '**'], italic: ['*', '*'], underline: ['<u>', '</u>'], strikethrough: ['~~', '~~'], code: ['`', '`'], highlight: ['<mark>', '</mark>'] };

/** The text cell somebody is writing in. */
export function writtenCell(): HTMLTextAreaElement | null {
  const field = document.activeElement;
  return field instanceof HTMLTextAreaElement && field.closest('.table-block') && field.inputMode !== 'decimal' ? field : null;
}

/** Puts the Markdown signs around the selected text of a cell, or takes them away. */
export function markCell(field: HTMLTextAreaElement, mark: Mark) {
  const [open, close] = SIGNS[mark], { value } = field;
  let { selectionStart: from, selectionEnd: to } = field;
  // Signs do not work next to a space.
  while (from < to && /\s/.test(value[from]!)) from++;
  while (to > from && /\s/.test(value[to - 1]!)) to--;
  const stars = (text: string) => text.match(/^\*+/)?.[0].length ?? 0;
  // Two stars are bold, so only an odd number of them holds an italic one.
  const isOdd = (text: string) => stars(text) % 2 === 1;
  const isMarked = open === '*' ? isOdd([...value.slice(0, from)].reverse().join('')) && isOdd(value.slice(to)) : value.slice(0, from).endsWith(open) && value.slice(to).startsWith(close);
  if (isMarked) {
    field.setRangeText(value.slice(from, to), from - open.length, to + close.length);
    field.setSelectionRange(from - open.length, to - open.length);
  } else {
    field.setRangeText(open + value.slice(from, to) + close, from, to);
    field.setSelectionRange(from + open.length, to + open.length);
  }
  field.dispatchEvent(new Event('input', { bubbles: true }));
}
