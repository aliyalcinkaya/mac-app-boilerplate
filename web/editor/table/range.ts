import { $addUpdateTag, HISTORY_PUSH_TAG } from 'lexical';
import { useRef, useState, type ClipboardEvent, type HTMLAttributes, type RefObject } from 'react';
import { tableHtml } from '../markdown/html';
import { notify } from '../notice';
import { t } from '../texts';
import { MAX_CELL, MAX_HEADING } from '../markdown/table';
import { cellsIn, notifyTooLong, ONE_CELL, tabsFrom } from './clipboard';
import { COLUMNS, ROWS, settled, type TableStyle, type Update } from './format';
import type { TableNode } from './node';

/** A row and a column on screen. Row 0 is the heading row. */
type Place = [number, number];
export type Range = { top: number; bottom: number; left: number; right: number };

function placeOf(target: EventTarget | null): Place | undefined {
  const cell = target instanceof Element ? target.closest<HTMLElement>('[data-pos]') : null;
  return cell ? (cell.dataset.pos!.split(':').map(Number) as Place) : undefined;
}
const between = ([r, c]: Place, [rr, cc]: Place): Range => ({ top: Math.min(r, rr), bottom: Math.max(r, rr), left: Math.min(c, cc), right: Math.max(c, cc) });

/** Selecting cells with the pointer, and cut, copy, paste and delete for them. */
export function useCellRange({ host, cells, shown, style, update, editable, focus }: {
  host: RefObject<HTMLDivElement | null>;
  /** The heading row and the rows on screen. */
  cells: readonly (readonly string[])[];
  /** Which rows of the document those are. */
  shown: readonly number[];
  style: TableStyle;
  update: Update;
  editable: boolean;
  focus: (row: number, column: number) => void;
}) {
  const [range, setRange] = useState<Range | null>(null);
  const anchor = useRef<Place | undefined>(undefined);
  const drag = useRef<{ pointer: number; crossed: boolean } | null>(null);

  function clear() {
    setRange(null);
    drag.current = null;
    anchor.current = undefined;
  }
  const put = (node: TableNode, row: number, column: number, text: string) => {
    if (row === 0) node.setHeader(column, text);
    else if (shown[row - 1] !== undefined) node.setCell(shown[row - 1]!, column, settled(style.column[column], text));
  };
  /** The cell in focus that is not being written in. */
  const single = (target: EventTarget | null): Range | null => {
    if (target instanceof Element && target.closest('textarea,input')) return null;
    if (host.current?.ownerDocument.getSelection()?.toString()) return null;
    const place = placeOf(target);
    return place ? between(place, place) : null;
  };

  function copy(event: ClipboardEvent, from: Range) {
    event.preventDefault();
    event.stopPropagation();
    const chosen = cells.slice(from.top, from.bottom + 1).map((row) => row.slice(from.left, from.right + 1));
    const isOne = chosen.length === 1 && chosen[0]!.length === 1;
    event.clipboardData.setData('text/plain', isOne ? chosen[0]![0]! : tabsFrom(chosen));
    if (isOne) event.clipboardData.setData(ONE_CELL, chosen[0]![0]!);
    else event.clipboardData.setData('text/html', tableHtml(chosen[0]!, chosen.slice(1), from.top === 0));
  }
  const empty = (from: Range) =>
    update((node) => {
      $addUpdateTag(HISTORY_PUSH_TAG);
      for (let row = from.top; row <= from.bottom; row++) for (let column = from.left; column <= from.right; column++) put(node, row, column, '');
    });

  function paste(event: ClipboardEvent) {
    const start: Place | undefined = range ? [range.top, range.left] : placeOf(event.target);
    const found = start && cellsIn(event.clipboardData);
    if (!editable || !start || !found) return;
    const isWriting = event.target instanceof HTMLTextAreaElement || event.target instanceof HTMLInputElement;
    if (!range && isWriting && !found.isTable) {
      const { value, selectionStart, selectionEnd, maxLength } = event.target as HTMLInputElement;
      const length = value.length - ((selectionEnd ?? 0) - (selectionStart ?? 0)) + event.clipboardData.getData('text/plain').length;
      if (maxLength < 0 || length <= maxLength) return;
      event.preventDefault();
      event.stopPropagation();
      return notifyTooLong();
    }
    event.preventDefault();
    event.stopPropagation();
    const [top, left] = start, pasted = found.cells;
    // One text fills the whole selection.
    const fills = range && pasted.length === 1 && pasted[0]!.length === 1;
    const height = fills ? range.bottom - top + 1 : pasted.length;
    const width = fills ? range.right - left + 1 : pasted.reduce((most, row) => Math.max(most, row.length), 0);
    if (pasted.some((row, down) => row.some((text) => text.length > (top + down ? MAX_CELL : MAX_HEADING)))) return notifyTooLong();
    update((node) => {
      const { __rows, __headers } = node.getLatest();
      const moreRows = Math.max(0, top + height - 1 - shown.length), moreColumns = Math.max(0, left + width - __headers.length);
      if ((moreRows && __rows.length + moreRows > ROWS) || (moreColumns && __headers.length + moreColumns > COLUMNS)) {
        notify(t('tableTooLarge', { rows: ROWS, columns: COLUMNS }));
        return;
      }
      $addUpdateTag(HISTORY_PUSH_TAG);
      for (let count = 0; count < moreColumns; count++) node.addColumn();
      for (let count = 0; count < moreRows; count++) node.addRow();
      for (let down = 0; down < height; down++) {
        for (let right = 0; right < width; right++) {
          const text = fills ? pasted[0]![0]! : (pasted[down]![right] ?? ''), row = top + down, column = left + right;
          // Rows that a filter hides are never written over: what does not fit goes into new ones.
          if (row > shown.length) node.setCell(__rows.length + row - 1 - shown.length, column, settled(style.column[column], text));
          else put(node, row, column, text);
        }
      }
    });
    if (height > 1 || width > 1) {
      setRange(between([top, left], [top + height - 1, left + width - 1]));
      host.current?.focus({ preventScroll: true });
    }
  }

  const events: HTMLAttributes<HTMLDivElement> = {
    onPointerDownCapture(event) {
      const { target } = event;
      if (event.button !== 0 || !event.isPrimary || !(target instanceof Element) || target.closest('button,[role=separator],a[href]')) return;
      const place = placeOf(target);
      if (!place) return;
      const isLonger = event.shiftKey && !!anchor.current;
      if (isLonger) {
        event.preventDefault();
        setRange(between(anchor.current!, place));
        host.current?.focus({ preventScroll: true });
      } else {
        setRange(null);
        anchor.current = place;
      }
      drag.current = { pointer: event.pointerId, crossed: isLonger };
    },
    onPointerMoveCapture(event) {
      const active = drag.current, from = anchor.current, block = host.current;
      if (!block || !from || active?.pointer !== event.pointerId || !(event.buttons & 1)) return;
      const under = block.ownerDocument.elementFromPoint(event.clientX, event.clientY);
      const place = under && block.contains(under) ? placeOf(under) : undefined;
      if (!place || (!active.crossed && from[0] === place[0] && from[1] === place[1])) return;
      active.crossed = true;
      event.preventDefault();
      setRange(between(from, place));
      if (block.ownerDocument.activeElement !== block) block.focus({ preventScroll: true });
      block.ownerDocument.getSelection()?.removeAllRanges();
    },
    onPointerUpCapture: () => void (drag.current = null),
    onPointerCancel: () => void (drag.current = null),
    onFocus(event) {
      if (event.target !== event.currentTarget) setRange(null);
    },
    onBlur(event) {
      if (!event.currentTarget.contains(event.relatedTarget)) clear();
    },
    onCopy(event) {
      const from = range ?? single(event.target);
      if (from) copy(event, from);
    },
    onCut(event) {
      const from = range ?? single(event.target);
      if (!from || !editable) return;
      copy(event, from);
      empty(from);
    },
    onPaste: paste,
    onKeyDown(event) {
      if (!range || event.target !== host.current) return;
      if (event.key === 'Delete' || event.key === 'Backspace') {
        if (editable) empty(range);
      } else if (event.key === 'Escape') {
        const { top, left } = range;
        clear();
        focus(top, left);
      } else return;
      event.preventDefault();
      event.stopPropagation();
    },
  };
  return { range, events, clear };
}
