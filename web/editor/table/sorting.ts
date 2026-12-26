import { t } from '../texts';
import { optionFor, type Edit, type Format } from './format';
import { dateIn, dateText, imageIn, isChecked, linkIn, numberText, numberValue, type Kind } from './values';

// Sorting and filtering change what is on screen, never the document.

export type Direction = 'up' | 'down';
export type Sort = { column: number; direction: Direction };
export type Filter = { column: number } & (
  | { kind: 'values'; values: string[] }
  | { kind: 'checkbox'; checked: boolean }
  | { kind: 'contains'; text: string }
  | { kind: 'empty' | 'filled' }
);

/** Stands for an empty cell among chosen values, which are never empty themselves. */
export const EMPTY = '';
const same = (left: string, right: string) => left.trim().toLowerCase() === right.trim().toLowerCase();
const natural = (left: string, right: string) => left.trim().localeCompare(right.trim(), undefined, { numeric: true, sensitivity: 'base' });

/** What a kind sorts by. Null sorts after everything that has a value. */
function rank(text: string, format: Format | undefined): number | null {
  switch (format?.kind) {
    case 'number': return numberValue(text);
    case 'date': return dateIn(text)?.getTime() ?? null;
    case 'status': {
      const at = format.options?.findIndex((option) => same(option.label, text)) ?? -1;
      return at < 0 ? null : at;
    }
    default: return null;
  }
}

export function compareCells(left: string, right: string, format: Format | undefined, direction: Direction): number {
  const turn = direction === 'up' ? 1 : -1;
  if (format?.kind === 'checkbox') return (Number(isChecked(right)) - Number(isChecked(left))) * turn;
  // Empty cells stay at the bottom both ways.
  if (!left.trim() || !right.trim()) return Number(!left.trim()) - Number(!right.trim());
  const a = rank(left, format), b = rank(right, format);
  if (a !== null && b !== null) return (a - b) * turn;
  if (a !== null || b !== null) return (a === null ? 1 : -1) * turn;
  const shown = (text: string) => (format?.kind === 'link' ? linkIn(text)?.label : format?.kind === 'image' ? imageIn(text)?.alt || imageIn(text)?.src : text) ?? text;
  return natural(shown(left), shown(right)) * turn;
}

export function matches(text: string, filter: Filter, format: Format | undefined): boolean {
  switch (filter.kind) {
    case 'values': return filter.values.some((value) => (value === EMPTY ? !text.trim() : same(value, text)));
    case 'checkbox': return isChecked(text) === filter.checked;
    case 'empty': return !text.trim();
    case 'filled': return !!text.trim();
    case 'contains': {
      const link = format?.kind === 'link' ? linkIn(text) : null;
      const shown = format?.kind === 'date' ? dateText(text) : format?.kind === 'number' ? numberText(text) : (link?.label ?? '');
      return `${text}\n${shown}`.toLowerCase().includes(filter.text.trim().toLowerCase());
    }
  }
}

/** Which rows show, in which order. */
export function shownRows(rows: readonly (readonly string[])[], columns: readonly Format[], sort: Sort | null, filters: readonly Filter[]): number[] {
  const shown = rows.flatMap((row, at) => (filters.every((filter) => matches(row[filter.column] ?? '', filter, columns[filter.column])) ? [at] : []));
  if (!sort) return shown;
  const cell = (at: number) => rows[at]![sort.column] ?? '';
  return shown.sort((a, b) => compareCells(cell(a), cell(b), columns[sort.column], sort.direction) || a - b);
}

export function valuesIn(rows: readonly (readonly string[])[], column: number, format: Format | undefined): string[] {
  const all = [...(format?.options ?? []).map((option) => option.label), ...rows.map((row) => row[column] ?? '')].map((value) => value.trim());
  const values = [...new Map(all.filter(Boolean).map((value) => [value.toLowerCase(), value])).values()];
  return all.includes('') ? [...values, EMPTY] : values;
}

export function filterText(filter: Filter, format?: Format): string {
  switch (filter.kind) {
    case 'checkbox': return t(filter.checked ? 'checked' : 'unchecked');
    case 'empty': return t('isEmpty');
    case 'filled': return t('isNotEmpty');
    case 'contains': return t('containsText', { text: filter.text.trim() });
    case 'values': {
      const names = filter.values.map((value) => (value === EMPTY ? t('emptyValue') : (optionFor(format?.options, value)?.label ?? value)));
      return names.slice(0, 2).join(', ') + (names.length > 2 ? ` +${names.length - 2}` : '');
    }
  }
}

export function sortText(kind: Kind, direction: Direction): string {
  const up = direction === 'up';
  switch (kind) {
    case 'number': return t(up ? 'lowestFirst' : 'highestFirst');
    case 'date': return t(up ? 'oldestFirst' : 'newestFirst');
    case 'checkbox': return t(up ? 'checkedFirst' : 'uncheckedFirst');
    case 'status': return t(up ? 'optionOrder' : 'optionOrderBack');
    default: return t(up ? 'aToZ' : 'zToA');
  }
}

/** Where a column is after an edit to the columns. Null when it is gone. */
export function movedColumn(column: number, edit: Edit, at: number, to = at): number | null {
  switch (edit) {
    case 'clear': return column;
    case 'delete': return column === at ? null : column > at ? column - 1 : column;
    case 'before': return column >= at ? column + 1 : column;
    case 'after': case 'duplicate': return column > at ? column + 1 : column;
    case 'move': {
      if (column === at) return to;
      if (at < to) return column > at && column <= to ? column - 1 : column;
      return column >= to && column < at ? column + 1 : column;
    }
  }
}
