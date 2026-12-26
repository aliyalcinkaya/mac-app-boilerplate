import Papa from 'papaparse';
import { isLink } from '../addresses';
import { joined, samePieces, type Marks, type Piece } from '../markdown/document';
import { readInline, writeInline } from '../markdown/inline';
import { excess, MAX_CELL, MAX_COLUMNS, MAX_HEADING, MAX_ROWS, tableAt, tableOf, type TableData } from '../markdown/table';
import { notify } from '../notice';
import { t } from '../texts';
import { imageText } from './values';

const BLOCKS = new Set(['P', 'DIV', 'LI', 'UL', 'OL', 'H1', 'H2', 'H3', 'H4', 'H5', 'H6', 'BLOCKQUOTE', 'PRE']);
const MARKS: Record<string, keyof Omit<Marks, 'link'>> = {
  STRONG: 'bold', B: 'bold', EM: 'italic', I: 'italic', U: 'underline', S: 'strike', DEL: 'strike', STRIKE: 'strike', CODE: 'code',
};

function marksOf(element: HTMLElement, around: Marks): Marks {
  const marks = { ...around }, { fontWeight, fontStyle, textDecoration, textDecorationLine } = element.style ?? {};
  const name = MARKS[element.tagName];
  if (name) marks[name] = true;
  // Some apps wrap everything in a <b> of normal weight.
  if (fontWeight) {
    if (/bold/.test(fontWeight) || Number(fontWeight) >= 600) marks.bold = true;
    else delete marks.bold;
  }
  if (fontStyle === 'italic') marks.italic = true;
  else if (fontStyle === 'normal') delete marks.italic;
  const line = `${textDecoration} ${textDecorationLine}`;
  if (line.includes('line-through')) marks.strike = true;
  if (line.includes('underline') && element.tagName !== 'A') marks.underline = true;
  const url = element.tagName === 'A' ? (element.getAttribute('href')?.trim() ?? '') : '';
  if (isLink(url)) marks.link = { url };
  return marks;
}

function piecesIn(parent: Node, marks: Marks, exact: boolean): Piece[] {
  const out: Piece[] = [];
  for (const child of parent.childNodes) {
    if (child.nodeType === 3) {
      out.push({ text: exact ? child.textContent! : child.textContent!.replace(/\s+/g, ' '), marks });
      continue;
    }
    if (child.nodeType !== 1) continue;
    const element = child as HTMLElement, tag = element.tagName;
    if (tag === 'SCRIPT' || tag === 'STYLE' || tag === 'META') continue;
    if (tag === 'BR') out.push({ text: '\n', marks: {} });
    else if (tag === 'IMG') out.push({ text: element.getAttribute('alt') ?? '', marks });
    else {
      const inside = piecesIn(element, marksOf(element, marks), exact || tag === 'PRE');
      if (BLOCKS.has(tag) && out.some((piece) => piece.text.trim()) && out.at(-1)?.text !== '\n') out.push({ text: '\n', marks: {} });
      if (tag === 'LI') out.push({ text: '- ', marks });
      out.push(...inside);
      if (BLOCKS.has(tag) && child.nextSibling) out.push({ text: '\n', marks: {} });
    }
  }
  return out;
}

/** Lines without spaces around them, and never two empty ones in a row. */
function tidied(pieces: Piece[]): Piece[] {
  const lines: Piece[][] = [[]];
  for (const piece of joined(pieces)) piece.text === '\n' ? lines.push([]) : lines.at(-1)!.push({ ...piece });
  for (const line of lines) {
    while (line.length && !(line[0]!.text = line[0]!.text.trimStart())) line.shift();
    while (line.length && !(line.at(-1)!.text = line.at(-1)!.text.trimEnd())) line.pop();
  }
  const kept = lines.filter((line, at) => line.length || (at > 0 && lines[at - 1]!.length));
  while (kept.length && !kept.at(-1)!.length) kept.pop();
  return joined(kept.flatMap((line, at) => (at ? [{ text: '\n', marks: {} }, ...line] : line)));
}

/** The Markdown a cell keeps for this writing. */
export function cellFrom(pieces: Piece[]): string {
  const wanted = joined(pieces);
  for (const care of ['plain', 'needed', 'all'] as const) {
    const text = writeInline(wanted, care);
    if (samePieces(readInline(text), wanted)) return text;
  }
  return writeInline(wanted, 'tags');
}

function cellIn(cell: Element): string {
  const image = cell.querySelector('img');
  if (image && !cell.textContent!.trim()) {
    const text = imageText(image.getAttribute('alt') ?? '', image.getAttribute('src') ?? '');
    if (text) return text;
  }
  return cellFrom(tidied(piecesIn(cell, {}, false)));
}

export function tableIn(table: Element): TableData | null {
  if (/^(?:presentation|none)$/i.test(table.getAttribute('role')?.trim() ?? '')) return null;
  const lines = [...table.querySelectorAll('tr')].filter((line) => line.closest('table') === table);
  const grid: string[][] = lines.map(() => []);
  for (const [at, line] of lines.entries()) {
    let column = 0;
    for (const cell of line.children) {
      if (cell.tagName !== 'TD' && cell.tagName !== 'TH') continue;
      while (grid[at]![column] !== undefined) column++;
      const span = (name: string, most: number) => Math.max(1, Math.min(Number(cell.getAttribute(name)) || 1, most));
      const wide = span('colspan', MAX_COLUMNS - column), high = span('rowspan', lines.length - at);
      const text = cellIn(cell);
      for (let down = 0; down < high; down++) for (let right = 0; right < wide; right++) grid[at + down]![column + right] = down || right ? '' : text;
      column += wide;
    }
  }
  const rows = grid.filter((row) => row.length);
  if (!rows.length || (rows.length === 1 && rows[0]!.length === 1 && !rows[0]![0]!.trim())) return null;
  return tableOf(rows);
}

export const tablesInHtml = (html: string): TableData[] =>
  /<table\b/i.test(html) ? [...new DOMParser().parseFromString(html, 'text/html').querySelectorAll('table')].flatMap((table) => tableIn(table) ?? []) : [];

export const notifyTooLong = () => notify(t('textTooLong', { cell: MAX_CELL, heading: MAX_HEADING }));

/** Says why a table is not pasted. Pasting a part of it would lose the rest without a word. */
export function isRefused(table: TableData): boolean {
  const reason = excess(table);
  if (reason === 'size') notify(t('tableTooLarge', { rows: MAX_ROWS, columns: MAX_COLUMNS }));
  if (reason === 'text') notifyTooLong();
  return !!reason;
}

/** Quote signs that do not add up are only signs. */
function tabbed(text: string): string[][] {
  const read = Papa.parse<string[]>(text, { delimiter: '\t' });
  return (read.errors.length ? Papa.parse<string[]>(text, { delimiter: '\t', quoteChar: '\0' }) : read).data;
}

/** Lines of cells with tabs between them, as spreadsheets copy them. Null for ordinary text that happens to hold a tab. */
export function tableInTabs(text: string): TableData | null {
  const plain = text.replace(/\r\n?/g, '\n').replace(/^\n+|\n+$/g, '');
  if (!plain.includes('\t') || !plain.includes('\n')) return null;
  const rows = tabbed(plain).filter((row) => row.some(Boolean));
  // Tabs before every line are how text is indented.
  const indent = rows.reduce((least, row) => Math.min(least, row.findIndex(Boolean)), Infinity);
  return rows.length > 1 && rows.every((row) => row.length >= indent + 2) ? tableOf(rows) : null;
}

/** Marks one copied cell, so that its lines and quote signs stay in one cell. */
export const ONE_CELL = 'application/x-shell-cell';

/** What a paste puts into cells. `isTable` is false for a text without columns, which belongs into the cell being written. */
export function cellsIn(data: Pick<DataTransfer, 'getData'>): { cells: string[][]; isTable: boolean } | null {
  const one = data.getData(ONE_CELL);
  if (one) return { cells: [[one]], isTable: false };
  const [table] = tablesInHtml(data.getData('text/html'));
  if (table) return { cells: [table.headers, ...table.rows], isTable: true };
  const text = data.getData('text/plain').replace(/\r\n?/g, '\n');
  if (!text) return null;
  const lines = text.trim().split('\n'), written = tableAt(lines, 0, true);
  if (written && written.end === lines.length) return { cells: [written.data.headers, ...written.data.rows], isTable: true };
  const cells = tabbed(text.replace(/\n$/, ''));
  return cells.length ? { cells, isTable: cells.some((row) => row.length > 1) } : null;
}

export const tabsFrom = (cells: readonly (readonly string[])[]) => Papa.unparse(cells as string[][], { delimiter: '\t', newline: '\n' });
