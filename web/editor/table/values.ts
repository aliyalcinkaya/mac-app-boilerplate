import { address, linkAt, readInline, writeInline } from '../markdown/inline';
import { textOf } from '../markdown/document';
import { completeAddress, isLink, isShownPicture } from '../addresses';

// What a typed column makes of the text in its cells. The cell itself always stays text.

export const KINDS = ['text', 'status', 'checkbox', 'number', 'date', 'link', 'image'] as const;
export type Kind = (typeof KINDS)[number];

const CHECKED = new Set(['true', 'yes', '1', '[x]', 'x', 'checked', '✓', '✅']);
const UNCHECKED = new Set(['', 'false', 'no', '0', '[ ]', '[]', 'unchecked', '☐', '❌', '✗']);
export const isChecked = (text: string) => CHECKED.has(text.trim().toLowerCase());
export const isUnchecked = (text: string) => UNCHECKED.has(text.trim().toLowerCase());
export const checkText = (checked: boolean) => (checked ? '[x]' : '[ ]');

const SCALE: Record<string, number> = { k: 1e3, K: 1e3, M: 1e6, B: 1e9 };
const NUMBER = /^([+\-−]?)(\s*(?:[A-Z]{0,3}\p{Sc}|[A-Z]{3}(?=\s))?\s*)(\d[\d.,\u00a0\u202f'’]*|[.,]\d+)(\s*(?:%|[x×kKMB]|\p{Sc}|[A-Z]{3})?)$/u;

type Parts = { sign: string; before: string; value: number; after: string };

/** A sign the person's language writes between thousands is that. Otherwise the last sign before one or two digits is the decimal one. */
function numberIn(text: string, language?: string): Parts | null {
  const match = text.trim().match(NUMBER);
  if (!match) return null;
  const digits = match[3]!.replace(/[\u00a0\u202f'’]/g, '');
  const group = new Intl.NumberFormat(language).formatToParts(12345.6).find((part) => part.type === 'group')?.value === '.' ? '.' : ',';
  const signs = digits.replace(/\d/g, '');
  let decimal = '';
  if (signs) {
    const last = signs.at(-1)!;
    const isGrouped = new RegExp(`^\\d{1,3}(?:\\${last}\\d{3})+$`).test(digits);
    if (new Set(signs).size > 2 || (signs.length > 1 && new Set(signs).size === 1 && !isGrouped)) return null;
    if (new Set(signs).size === 2 || !isGrouped || (signs.length === 1 && last !== group)) decimal = last;
    if (decimal && signs.indexOf(decimal) !== signs.length - 1) return null;
  }
  const plain = [...digits].filter((sign) => /\d/.test(sign) || sign === decimal).join('').replace(decimal || '.', '.');
  const value = Number(plain);
  return Number.isFinite(value) ? { sign: match[1]!, before: match[2]!, value, after: match[4]! } : null;
}

export function numberText(text: string, language?: string): string {
  const found = numberIn(text, language);
  if (!found) return text.trim();
  return found.sign + found.before + new Intl.NumberFormat(language, { maximumFractionDigits: 6 }).format(found.value) + found.after;
}

/** A number and what is written around it, such as `$` or ` %`. */
export function numberParts(text: string, language?: string): { before: string; value: number; after: string } | null {
  const found = numberIn(text, language);
  if (!found) return null;
  const scale = SCALE[found.after.trim()];
  return { before: found.before, value: (/[-−]/.test(found.sign) ? -1 : 1) * found.value * (scale ?? 1), after: scale ? '' : found.after };
}
export const numberValue = (text: string, language?: string): number | null => numberParts(text, language)?.value ?? null;

/** Dates are kept as `2026-01-31`, whatever they look like on screen. */
export function dateIn(text: string): Date | null {
  const match = text.trim().match(/^(\d{4})-(\d{2})-(\d{2})$/);
  if (!match) return null;
  const date = new Date(`${match[0]}T00:00:00Z`);
  return !Number.isNaN(date.getTime()) && date.toISOString().startsWith(match[0]) ? date : null;
}

export function dateText(text: string, language?: string): string {
  const date = dateIn(text);
  return date ? new Intl.DateTimeFormat(language, { dateStyle: 'medium', timeZone: 'UTC' }).format(date) : text.trim();
}

export function today(now = new Date()): string {
  return [now.getFullYear(), now.getMonth() + 1, now.getDate()].map((part) => String(part).padStart(2, '0')).join('-');
}

const written = (label: string, url: string) => `[${writeInline([{ text: label.replace(/\s+/g, ' ').trim(), marks: {} }], 'all')}](${address({ url })})`;
function readWritten(text: string) {
  const signs = Array.from(text);
  const found = linkAt(signs, 0);
  return found && found.end === signs.length ? { label: textOf(readInline(found.label)).trim(), url: found.link.url } : null;
}

export function linkIn(text: string): { label: string; url: string } | null {
  const trimmed = text.trim();
  const found = trimmed.startsWith('[') ? readWritten(trimmed) : { label: '', url: trimmed };
  if (!found || !isLink(found.url)) return null;
  if (found.label) return found;
  const { protocol, hostname, pathname } = new URL(found.url);
  if (protocol === 'mailto:') return { label: found.url.slice(7), url: found.url };
  const path = pathname.replace(/\/$/, '');
  return { label: hostname + (path.length > 24 ? `${path.slice(0, 24)}…` : path) || found.url, url: found.url };
}

/** Empty when this is no address a person could open. */
export function linkText(label: string, typed: string): string {
  const url = completeAddress(typed);
  if (!url) return '';
  return label.trim() && label.trim() !== url ? written(label, url) : url;
}

const isPicture = (src: string) => !/\s/.test(src) && src !== '' && (isShownPicture(src) || /^https?:\/\//i.test(src));

export function imageIn(text: string): { alt: string; src: string } | null {
  const trimmed = text.trim();
  if (trimmed.startsWith('![')) {
    const found = readWritten(trimmed.slice(1));
    return found && isPicture(found.url) ? { alt: found.label, src: found.url } : null;
  }
  // Words alone are no picture; an address needs a slash or a scheme.
  return trimmed.includes('/') && isPicture(trimmed) ? { alt: '', src: trimmed } : null;
}

export function imageText(alt: string, src: string): string {
  return isPicture(src.trim()) ? `!${written(alt, src.trim())}` : '';
}
