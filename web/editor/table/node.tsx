import { $insertNodeToNearestRoot } from '@lexical/utils';
import { $createParagraphNode, $getSelection, $isParagraphNode, $setSelection, DecoratorNode, type DOMConversionMap, type LexicalNode, type NodeKey, type SerializedLexicalNode } from 'lexical';
import type { ReactNode } from 'react';
import { tableHtml } from '../markdown/html';
import { checkedTable, MAX_CELL, MAX_HEADING, writeTable, type TableData } from '../markdown/table';
import { t } from '../texts';
import { notifyTooLong, tableIn } from './clipboard';
import { COLUMNS, ROWS, setChart, setFormat, styleOf } from './format';
import { TableView } from './view';

const OWN_EVENTS = ['keydown', 'beforeinput', 'input', 'compositionstart', 'compositionend', 'copy', 'cut', 'paste'];

/** Rows of Markdown texts. The heading row is always there; the style says whether it looks like one. */
export class TableNode extends DecoratorNode<ReactNode> {
  __headers: string[];
  __rows: string[][];

  static getType() {
    return 'table';
  }
  static clone(node: TableNode) {
    return new TableNode(node.__headers, node.__rows, node.__key);
  }
  static importJSON(saved: SerializedLexicalNode & Partial<TableData>) {
    const { headers, rows } = checkedTable(saved);
    return new TableNode(headers, rows).updateFromJSON(saved);
  }
  static importDOM(): DOMConversionMap | null {
    return {
      table: (element: HTMLElement) => {
        const data = tableIn(element);
        // The cells are read already, so their content is not read again as paragraphs.
        return data && { conversion: () => ({ node: $createTableNode(data), forChild: () => null }), priority: 2 };
      },
    };
  }

  constructor(headers: string[], rows: string[][], key?: NodeKey) {
    super(key);
    this.__headers = headers;
    this.__rows = rows;
  }
  exportJSON() {
    return { ...super.exportJSON(), headers: this.__headers, rows: this.__rows };
  }
  exportDOM() {
    const holder = document.createElement('div'), style = styleOf(this);
    holder.innerHTML = tableHtml(this.__headers, this.__rows, style.headerRow, style.column);
    return { element: holder.firstElementChild as HTMLElement };
  }
  getTextContent() {
    return writeTable({ headers: this.__headers, rows: this.__rows });
  }
  createDOM() {
    const element = document.createElement('div');
    element.className = 'table';
    // Keys and pastes in a cell are not meant for the text around the table, which would answer them too.
    for (const name of OWN_EVENTS) element.addEventListener(name, (event) => event.stopPropagation());
    return element;
  }
  updateDOM(): false {
    return false;
  }
  isInline(): false {
    return false;
  }
  isIsolated(): true {
    return true;
  }

  // A text that does not fit changes nothing. A part of it, such as half an address, would be worse.
  setHeader(column: number, text: string) {
    if (text.length > MAX_HEADING) return notifyTooLong();
    const table = this.getWritable();
    if (column in table.__headers) table.__headers = table.__headers.with(column, text);
  }
  setCell(row: number, column: number, text: string) {
    if (text.length > MAX_CELL) return notifyTooLong();
    const table = this.getWritable();
    if (table.__rows[row] && column in table.__headers) table.__rows = table.__rows.with(row, table.__rows[row].with(column, text));
  }
  addRow() {
    const table = this.getWritable();
    if (table.__rows.length < ROWS) table.__rows = [...table.__rows, table.__headers.map(() => '')];
  }
  addColumn() {
    const table = this.getWritable();
    if (table.__headers.length >= COLUMNS) return;
    table.__headers = [...table.__headers, t('columnNumber', { number: table.__headers.length + 1 })];
    table.__rows = table.__rows.map((row) => [...row, '']);
  }
  decorate() {
    return <TableView nodeKey={this.__key} headers={this.__headers} rows={this.__rows} style={styleOf(this)} />;
  }
}

export const $createTableNode = ({ headers, rows }: TableData) => new TableNode(headers, rows);
export const $isTableNode = (node: LexicalNode | null | undefined): node is TableNode => node instanceof TableNode;

/** Puts a block at the cursor, in place of an empty line, with a line to go on writing below it. */
export function $insertBlock(block: LexicalNode) {
  const line = $getSelection()?.getNodes()[0]?.getTopLevelElement();
  if ($isParagraphNode(line) && line.isEmpty()) line.replace(block);
  else $insertNodeToNearestRoot(block);
  if (!block.getNextSibling()) block.insertAfter($createParagraphNode());
}

/** The table that was just made here. The cursor goes into it once it is drawn. */
export const fresh = { key: '' };
export function $insertTable() {
  const table = $createTableNode({ headers: [t('firstHeading'), t('secondHeading')], rows: [['', ''], ['', '']] });
  $insertBlock(table);
  $setSelection(null);
  fresh.key = table.getKey();
}

/** A chart of a few made-up numbers, with its table open to write the real ones in. */
export function $insertChart() {
  const month = (at: number) => new Intl.DateTimeFormat(undefined, { month: 'long', timeZone: 'UTC' }).format(new Date(Date.UTC(2026, at, 15)));
  const table = $createTableNode({ headers: [t('month'), t('value')], rows: [12, 19, 15, 24].map((value, at) => [month(at), String(value)]) });
  setFormat(table, 'column', 1, { kind: 'number' });
  setChart(table, { kind: 'bar', table: true });
  $insertBlock(table);
  $setSelection(null);
  fresh.key = table.getKey();
}
