import type { SavedTable } from './document';

export const MAX_COLUMNS = 20;
export const MAX_ROWS = 500;
export const MAX_HEADING = 500;
export const MAX_CELL = 5_000;

export type TableData = { headers: string[]; rows: string[][] };
export type Align = 'left' | 'center' | 'right';

/** A table can be drawn as a chart. In Markdown a comment on the line above it says so, which other apps do not show. */
export const CHARTS = ['bar', 'line', 'area', 'pie'] as const;
export type ChartKind = (typeof CHARTS)[number];
export const chartIn = (line: string) => line.match(/^ {0,3}<!-- *chart: *(bar|line|area|pie) *-->[ \t]*$/i)?.[1]!.toLowerCase() as ChartKind | undefined;

/** Cells hold Markdown. A table keeps its line breaks as `<br>` and cannot hold a bare `|`. */
const cellFrom = (text: string) => text.replace(/<br ?\/?>/gi, '\n').replaceAll('&#124;', '|').trim();
const cellTo = (text: string) =>
  text.trim().replace(/\r\n?|\n/g, '<br>').replace(/(\\*)\|/g, (_, slashes: string) => (slashes ? `${slashes}&#124;` : '\\|')).replace(/(?<!\\)(?:\\\\)*\\$/, '$&\\');
/** A cell as it is after it has been in Markdown. */
export const settledCell = (text: string) => cellFrom(cellTo(text));

export function rowCells(line: string, bare = false): string[] | null {
  let row = line.trim();
  const framed = row.length > 1 && row.startsWith('|') && /[^\\]\|$|^\|\|$/.test(row);
  if (framed) row = row.slice(1, -1);
  else if (bare && row.includes('|')) row = row.replace(/^\|/, '').replace(/([^\\])\|$/, '$1');
  else return null;
  const cells = [''];
  for (let at = 0; at < row.length; at++) {
    if (row[at] === '\\' && row[at + 1] === '|') cells[cells.length - 1] += row[++at];
    else if (row[at] === '\\' && at + 1 < row.length) cells[cells.length - 1] += row[at]! + row[++at]!;
    else if (row[at] === '|') cells.push('');
    else cells[cells.length - 1] += row[at];
  }
  return cells.map(cellFrom);
}

const tidy = (headers: string[], rows: string[][]): TableData => ({ headers, rows: rows.map((row) => headers.map((_, at) => row[at] ?? '')) });

/** As wide as its longest row. */
export function tableOf([headers = [], ...rows]: readonly (readonly string[])[]): TableData {
  const width = rows.reduce((most, row) => Math.max(most, row.length), headers.length);
  return tidy(Array.from({ length: width }, (_, at) => headers[at] ?? ''), rows as string[][]);
}

/** What about a table is more than the editor holds. */
export function excess({ headers, rows }: TableData): 'size' | 'text' | null {
  if (headers.length > MAX_COLUMNS || rows.length > MAX_ROWS) return 'size';
  return headers.some((text) => text.length > MAX_HEADING) || rows.some((row) => row.some((text) => text.length > MAX_CELL)) ? 'text' : null;
}

export function checkedTable(value: unknown): TableData {
  const { headers, rows } = (value ?? {}) as Partial<TableData>;
  const texts = (list: unknown): list is string[] => Array.isArray(list) && list.every((text) => typeof text === 'string');
  if (!texts(headers) || !headers.length || !Array.isArray(rows) || !rows.every(texts)) throw new Error('This is not a table');
  return tidy(headers, rows);
}

/** `pasted` also takes tables without outer pipes, and rows longer than the heading. `fits` is false when the editor cannot hold all of it. */
export function tableAt(lines: string[], start: number, pasted = false): { data: TableData; align: (Align | undefined)[]; end: number; fits: boolean } | null {
  const bare = pasted && !(rowCells(lines[start] ?? '') && rowCells(lines[start + 1] ?? ''));
  const headers = rowCells(lines[start] ?? '', bare);
  const divider = headers && rowCells(lines[start + 1] ?? '', bare);
  if (!headers || !divider || divider.length !== headers.length || (bare && headers.length < 2)) return null;
  if (!divider.every((cell) => /^:?-+:?$/.test(cell))) return null;
  const rows: string[][] = [];
  let end = start + 2;
  for (; end < lines.length; end++) {
    const row = rowCells(lines[end]!, bare);
    if (!row) break;
    rows.push(row);
  }
  if (bare && !rows.length) return null;
  const align = divider.map((cell) => (cell.startsWith(':') ? (cell.endsWith(':') ? 'center' : 'left') : cell.endsWith(':') ? 'right' : undefined));
  const data = tableOf([headers, ...rows]);
  return { data, align, end, fits: !excess(data) && (pasted || data.headers.length === headers.length) };
}

export function writeTable({ headers, rows }: TableData, align: (Align | undefined)[] = []): string {
  const row = (cells: string[]) => `| ${cells.map(cellTo).join(' | ')} |`;
  const signs = { left: ':--', center: ':-:', right: '--:' };
  return [row(headers), `| ${headers.map((_, at) => (align[at] ? signs[align[at]!] : '---')).join(' | ')} |`, ...rows.map(row)].join('\n');
}

type SavedFormat = { column?: { align?: Align }[]; chart?: { kind?: ChartKind } };
const formatOf = (table: SavedTable) => table.$?.tableFormat as SavedFormat | undefined;
export const alignOf = (table: SavedTable) => (formatOf(table)?.column ?? []).map((column) => column.align);
/** Nothing for a table that is too large to come back as one. */
export const chartOf = (table: SavedTable) => (excess(table) ? undefined : formatOf(table)?.chart?.kind);

export function savedTable({ headers, rows }: TableData, align: (Align | undefined)[] = [], chart?: ChartKind): SavedTable {
  const column = align.map((side) => (side ? { align: side } : {}));
  while (column.length && !('align' in column.at(-1)!)) column.pop();
  const format = { row: [], column, headerRow: true, headerColumn: false, ...(chart ? { chart: { kind: chart } } : {}) };
  return { type: 'table', version: 1, headers, rows, ...(column.length || chart ? { $: { tableFormat: format } } : {}) };
}
