import { $addUpdateTag, $getState, $setState, createState, HISTORY_PUSH_TAG } from 'lexical';
import { t, type Text } from '../texts';
import { CHARTS, type Align, type ChartKind } from '../markdown/table';
import { checkText, dateIn, isChecked, isUnchecked, KINDS, type Kind } from './values';
import type { TableNode } from './node';

export const COLORS = ['gray', 'brown', 'orange', 'yellow', 'green', 'blue', 'purple', 'pink', 'red'] as const;
export type Color = (typeof COLORS)[number];
export const ink = (color: Color) => `var(--ink-${color})`;
export const tint = (color: Color) => `var(--tint-${color})`;

export type Option = { label: string; color: Color };
export type Format = { text?: Color; background?: Color; width?: number; kind?: Kind; options?: Option[]; align?: Align };
/** `table` shows the table below its chart. */
export type Chart = { kind: ChartKind; table?: boolean };
export type TableStyle = { row: Format[]; column: Format[]; headerRow: boolean; headerColumn: boolean; chart?: Chart };
export type Axis = 'row' | 'column';
export type Edit = 'before' | 'after' | 'duplicate' | 'clear' | 'delete' | 'move';
export type Update = (change: (node: TableNode) => void) => void;

/** How large a table can be made here. One that arrives larger stays whole. */
export const COLUMNS = 12;
export const ROWS = 100;
export const OPTIONS = 25;
export const OPTION_LENGTH = 80;
const NARROWEST = 64, WIDEST = 1200;

const key = (label: string) => label.trim().toLowerCase();
const isColor = (value: unknown): value is Color => COLORS.includes(value as Color);

function checkedOptions(value: unknown): Option[] {
  const seen = new Set<string>();
  return (Array.isArray(value) ? value : []).flatMap((option) => {
    const label = typeof option?.label === 'string' ? option.label.trim() : '';
    if (!label || label.length > OPTION_LENGTH || seen.has(key(label)) || seen.size >= OPTIONS) return [];
    seen.add(key(label));
    return [{ label, color: isColor(option.color) ? option.color : 'gray' }];
  });
}

function checkedFormat(value: unknown): Format {
  const from = (value ?? {}) as Format, format: Format = {};
  if (isColor(from.text)) format.text = from.text;
  if (isColor(from.background)) format.background = from.background;
  if (typeof from.width === 'number' && Number.isFinite(from.width)) format.width = Math.max(NARROWEST, Math.min(WIDEST, from.width));
  if (KINDS.includes(from.kind!) && from.kind !== 'text') format.kind = from.kind;
  if (format.kind === 'status') format.options = checkedOptions(from.options);
  if (from.align === 'left' || from.align === 'center' || from.align === 'right') format.align = from.align;
  return format;
}

const state = createState('tableFormat', {
  parse(value): TableStyle {
    const from = (value ?? {}) as Partial<TableStyle>;
    const formats = (list: unknown, most: number) => (Array.isArray(list) ? list.slice(0, most).map(checkedFormat) : []);
    const chart = CHARTS.includes(from.chart?.kind as ChartKind) ? { chart: { kind: from.chart!.kind, ...(from.chart!.table === true ? { table: true } : {}) } } : {};
    return { row: formats(from.row, 501), column: formats(from.column, 20), headerRow: from.headerRow !== false, headerColumn: from.headerColumn === true, ...chart };
  },
  isEqual: (left, right) => left === right || JSON.stringify(left) === JSON.stringify(right),
});
export const styleOf = (node: TableNode) => $getState(node, state);

function trimmed(formats: Format[]) {
  while (formats.length && !Object.keys(formats.at(-1)!).length) formats.pop();
  return formats;
}
const filled = (formats: readonly Format[], length: number): Format[] => Array.from({ length: Math.max(length, formats.length) }, (_, at) => formats[at] ?? {});

function changeFormat(node: TableNode, axis: Axis, index: number, change: (format: Format) => Format) {
  $addUpdateTag(HISTORY_PUSH_TAG);
  const style = styleOf(node), next = filled(style[axis], index + 1);
  next[index] = checkedFormat(change(next[index]!));
  $setState(node, state, { ...style, [axis]: trimmed(next) });
}

export function setHeaders(node: TableNode, name: 'headerRow' | 'headerColumn', on: boolean) {
  $addUpdateTag(HISTORY_PUSH_TAG);
  $setState(node, state, (style) => ({ ...style, [name]: on }));
}
/** Nothing makes it a table again. */
export function setChart(node: TableNode, chart?: Chart) {
  $addUpdateTag(HISTORY_PUSH_TAG);
  $setState(node, state, ({ chart: _, ...style }) => ({ ...style, ...(chart ? { chart } : {}) }));
}
export const setFormat = (node: TableNode, axis: Axis, index: number, change: Format) => changeFormat(node, axis, index, (format) => ({ ...format, ...change }));
export function fitColumns(node: TableNode) {
  $addUpdateTag(HISTORY_PUSH_TAG);
  $setState(node, state, (style) => ({ ...style, column: trimmed(style.column.map(({ width: _, ...format }) => format)) }));
}

const startOptions = (): Option[] => [
  { label: t('notStarted'), color: 'gray' },
  { label: t('inProgress'), color: 'blue' },
  { label: t('blocked'), color: 'red' },
  { label: t('done'), color: 'green' },
];
const TURN: Color[] = ['blue', 'purple', 'yellow', 'orange', 'pink', 'green', 'gray'];
export const nextColor = (count: number) => TURN[count % TURN.length]!;

export const optionFor = (options: readonly Option[] | undefined, value: string) => (value.trim() ? options?.find((option) => key(option.label) === key(value)) : undefined);

/** The words already in the column become its options. */
function optionsFrom(rows: readonly (readonly string[])[], column: number): Option[] {
  const known = startOptions();
  const labels = [...new Map(rows.map((row) => (row[column] ?? '').trim()).filter((label) => label && label.length <= OPTION_LENGTH).map((label) => [key(label), label])).values()].slice(0, OPTIONS);
  return labels.length ? labels.map((label, at) => ({ label, color: optionFor(known, label)?.color ?? nextColor(at) })) : known;
}

export function setKind(node: TableNode, column: number, kind: Kind) {
  const rows = node.getLatest().__rows;
  changeFormat(node, 'column', column, (format) => ({ ...format, kind, options: kind === 'status' ? (format.options?.length ? format.options : optionsFrom(rows, column)) : undefined }));
}

export function addOption(node: TableNode, column: number, typed: string): Option | null {
  const label = typed.trim(), options = styleOf(node).column[column]?.options ?? [];
  const known = optionFor(options, label);
  if (known || !label || label.length > OPTION_LENGTH || options.length >= OPTIONS) return known ?? null;
  const option = { label, color: optionFor(startOptions(), label)?.color ?? nextColor(options.length) };
  changeFormat(node, 'column', column, (format) => ({ ...format, kind: 'status', options: [...options, option] }));
  return option;
}

/** Cells that hold the old name take the new one. */
export function renameOption(node: TableNode, column: number, from: string, typed: string) {
  const label = typed.trim(), options = styleOf(node).column[column]?.options ?? [];
  const known = optionFor(options, label);
  if (!label || label.length > OPTION_LENGTH || (known && key(known.label) !== key(from)) || !optionFor(options, from)) return;
  const table = node.getWritable();
  table.__rows = table.__rows.map((row) => (key(row[column] ?? '') === key(from) ? row.with(column, label) : row));
  changeFormat(node, 'column', column, (format) => ({ ...format, options: options.map((option) => (key(option.label) === key(from) ? { ...option, label } : option)) }));
}
export const colorOption = (node: TableNode, column: number, label: string, color: Color) =>
  changeFormat(node, 'column', column, (format) => ({ ...format, options: format.options?.map((option) => (key(option.label) === key(label) ? { ...option, color } : option)) }));
export const removeOption = (node: TableNode, column: number, label: string) =>
  changeFormat(node, 'column', column, (format) => ({ ...format, options: format.options?.filter((option) => key(option.label) !== key(label)) }));

/** Pasted text, as a column of this kind keeps it. */
export function settled(format: Format | undefined, text: string): string {
  switch (format?.kind) {
    case undefined: case 'text': return text;
    case 'status': return optionFor(format.options, text)?.label ?? text.trim();
    case 'checkbox': return isChecked(text) || isUnchecked(text) ? checkText(isChecked(text)) : text.trim();
    case 'date': return dateIn(text) || !text.trim() ? text.trim() : looseDate(text);
    default: return text.trim();
  }
}

const MONTHS = ['january', 'february', 'march', 'april', 'may', 'june', 'july', 'august', 'september', 'october', 'november', 'december'];
const LONG_DATE = /^(?:(?:mon|tue|wed|thu|fri|sat|sun)\p{L}*\.?,? )?(?:(\p{L}+)\.?[ -](\d{1,2})|(\d{1,2})\.?[ -](\p{L}+)\.?),?[ -](\d{4})$/iu;

/** Only dates that name the month are clear in every language. Anything but one whole date stays as it is. */
function looseDate(text: string) {
  const found = text.trim().match(LONG_DATE), name = (found?.[1] ?? found?.[4] ?? '').toLowerCase();
  const month = 1 + MONTHS.findIndex((one) => name === one || name === one.slice(0, 3) || (name === 'sept' && one === 'september'));
  const date = `${found?.[5]}-${String(month).padStart(2, '0')}-${(found?.[2] ?? found?.[3] ?? '').padStart(2, '0')}`;
  return dateIn(date) ? date : text.trim();
}

/** Changes the cells and their formatting together. Row 0 is the heading row. */
export function editAxis(node: TableNode, axis: Axis, index: number, edit: Edit, to = index) {
  const { __headers, __rows } = node.getLatest();
  const cells = [__headers, ...__rows], size = axis === 'row' ? cells.length : __headers.length;
  if (index < 0 || index >= size || to < 0 || to >= size || (edit === 'delete' && size === 1)) return;
  if (['before', 'after', 'duplicate'].includes(edit) && size >= (axis === 'row' ? ROWS + 1 : COLUMNS)) return;
  const changed = <T>(values: readonly T[], blank: T): T[] => {
    const next = [...values];
    if (edit === 'move') next.splice(to, 0, ...next.splice(index, 1));
    else if (edit === 'clear') next[index] = blank;
    else if (edit === 'delete') next.splice(index, 1);
    else next.splice(index + (edit === 'before' ? 0 : 1), 0, edit === 'duplicate' ? values[index]! : blank);
    return next;
  };
  $addUpdateTag(HISTORY_PUSH_TAG);
  const next = axis === 'row' ? changed(cells, __headers.map(() => '')) : cells.map((row) => changed(row, ''));
  const table = node.getWritable();
  table.__headers = next[0]!;
  table.__rows = next.slice(1);
  const style = styleOf(node);
  if (edit !== 'clear' && style[axis].length) $setState(node, state, { ...style, [axis]: trimmed(changed(filled(style[axis], size), {})) });
}

export const kindText: Record<Kind, Text> = { text: 'text', status: 'status', checkbox: 'checkbox', number: 'number', date: 'date', link: 'link', image: 'photo' };
