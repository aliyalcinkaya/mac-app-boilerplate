import { useLexicalComposerContext } from '@lexical/react/LexicalComposerContext';
import { useLexicalEditable } from '@lexical/react/useLexicalEditable';
import { useLexicalNodeSelection } from '@lexical/react/useLexicalNodeSelection';
import { $getNodeByKey, COMMAND_PRIORITY_LOW, HISTORY_MERGE_TAG, HISTORY_PUSH_TAG, KEY_ENTER_COMMAND, REDO_COMMAND, SKIP_DOM_SELECTION_TAG, UNDO_COMMAND, type NodeKey } from 'lexical';
import { ArrowDown, ArrowUp, ChevronDown, GripHorizontal, GripVertical, ListFilter, Plus, X } from 'lucide-react';
import { useCallback, useEffect, useMemo, useRef, useState, type KeyboardEvent, type MouseEvent, type PointerEvent as ReactPointerEvent } from 'react';
import { t } from '../texts';
import { Menu, MenuCheck, MenuContent, MenuInside, MenuItem, MenuSeparator, MenuTrigger } from '../ui/menu';
import { Cell, type CellProps, type Cursor } from './cells';
import { ChartChoices, ChartView } from './chart-view';
import {
  addOption, colorOption, COLUMNS, editAxis, fitColumns, ink, removeOption, renameOption, ROWS, setChart, setFormat, setHeaders, setKind, tint, type Axis, type Edit, type TableStyle,
} from './format';
import { AxisMenu, type Target } from './menus';
import { toggleMark, type Mark } from '../actions';
import { writtenCell } from './marks';
import { $isTableNode, fresh, type TableNode } from './node';
import type { OptionActions } from './options';
import { useCellRange } from './range';
import { filterText, movedColumn, shownRows, sortText, valuesIn, type Filter, type Sort } from './sorting';

const DRAG_TYPE = 'application/x-table-axis';
/** Pauses longer than this start a new undo step. */
const PAUSE = 1000;
const DEFAULT_WIDTH = 140;

type Drag = { axis: Axis; from: number; over: number };
type Props = { nodeKey: NodeKey; headers: string[]; rows: string[][]; style: TableStyle };

const MARK_KEYS: Record<string, Mark> = { b: 'bold', i: 'italic', u: 'underline' };

export function TableView({ nodeKey, headers, rows, style }: Props) {
  const [editor] = useLexicalComposerContext();
  const editable = useLexicalEditable();
  const [isSelected, select] = useLexicalNodeSelection(nodeKey);
  const host = useRef<HTMLDivElement>(null), table = useRef<HTMLTableElement>(null);
  const [current, setCurrent] = useState<[number, number]>([-1, -1]);
  const [writing, setWriting] = useState<{ row: number; column: number; at: Cursor } | null>(null);
  const [target, setTarget] = useState<Target | null>(null);
  const [menu, setMenu] = useState(false);
  const [sort, setSort] = useState<Sort | null>(null);
  const [filters, setFilters] = useState<Filter[]>([]);
  const [drag, setDrag] = useState<Drag | null>(null);
  const [sizing, setSizing] = useState<number[] | null>(null);
  const typed = useRef({ cell: '', at: 0 });
  const { chart } = style;
  // Who may not write can still look at the numbers.
  const [isLooking, setLooking] = useState(false);
  const isOpen = !chart || (editable ? !!chart.table : isLooking);

  // At once, so that a field being written in never shows an older text for a moment and loses its cursor.
  const update = useCallback(
    (change: (node: TableNode) => void, tag?: string) =>
      editor.update(() => {
        const node = $getNodeByKey(nodeKey);
        if ($isTableNode(node)) change(node);
      }, { discrete: true, tag: [SKIP_DOM_SELECTION_TAG, ...(tag ? [tag] : [])] }),
    [editor, nodeKey],
  );

  // Undo can take a column away that was sorted.
  const sorted = sort && sort.column < headers.length ? sort : null;
  const filtered = useMemo(() => filters.filter((filter) => filter.column < headers.length), [filters, headers.length]);
  const isChanged = !!sorted || filtered.length > 0;
  const inOrder = useMemo(() => shownRows(rows, style.column, sorted, filtered), [rows, style, sorted, filtered]);
  // While the cursor is in the table its rows stay where they are, or the next letter would go into another row.
  const [isInside, setInside] = useState(false);
  const held = useRef<{ key: unknown[]; shown: number[] } | null>(null);
  const holdKey = [rows.length, sorted, filtered];
  const shown = isInside && held.current?.key.every((part, at) => part === holdKey[at]) ? held.current.shown : inOrder;
  held.current = isInside ? { key: holdKey, shown } : null;
  const cells = useMemo(() => [headers, ...shown.map((at) => rows[at]!)], [headers, rows, shown]);
  /** Where a row of the table is on screen. */
  const onScreen = (row: number) => (row ? shown.indexOf(row - 1) + 1 : 0);
  const nameOf = (column: number) => headers[column]?.trim() || t('columnNumber', { number: column + 1 });

  const focusShown = (row: number, column: number) =>
    requestAnimationFrame(() => host.current?.querySelector<HTMLElement>(`[data-pos="${row}:${column}"] :is(textarea, [data-shown])`)?.focus());
  /** Puts the cursor into a cell, writing where that is typing. */
  function focus(row: number, column: number, at: Cursor = 'end') {
    if (!editable) return;
    const kind = row ? (style.column[column]?.kind ?? 'text') : 'text';
    setCurrent([row, column]);
    setWriting(kind === 'text' || kind === 'number' ? { row, column, at } : null);
    focusShown(row, column);
  }
  const range = useCellRange({ host, cells, shown, style, update, editable, focus });
  const showTable = (on: boolean) => (editable && chart ? update((node) => setChart(node, { ...chart, table: on })) : setLooking(on));

  useEffect(() => {
    if (fresh.key !== nodeKey) return;
    fresh.key = '';
    focus(0, 0, 'all');
  }, []);
  // Return on a table that the arrow keys have reached goes into it.
  useEffect(() => {
    if (!isSelected || !editable) return;
    return editor.registerCommand(KEY_ENTER_COMMAND, (event) => {
      event?.preventDefault();
      if (!isOpen) showTable(true);
      focus(0, 0);
      return true;
    }, COMMAND_PRIORITY_LOW);
  });

  function changeView(next: { sort?: Sort | null; filters?: Filter[] }) {
    range.clear();
    if (next.sort !== undefined) setSort(next.sort);
    if (next.filters) setFilters(next.filters);
  }
  const setFilter = (column: number, filter: Filter | null) => changeView({ filters: [...filters.filter((one) => one.column !== column), ...(filter ? [filter] : [])].sort((a, b) => a.column - b.column) });
  const showAll = () => changeView({ sort: null, filters: [] });
  /** Edits rows or columns. Sorting and filters stay with the columns they belong to. */
  function edit(axis: Axis, at: number, change: Edit, to = at) {
    update((node) => editAxis(node, axis, at, change, to));
    if (axis === 'row') return;
    const moved = <T extends { column: number }>(one: T): T[] => {
      const column = movedColumn(one.column, change, at, to);
      return column === null ? [] : [{ ...one, column }];
    };
    setSort(sort && (moved(sort)[0] ?? null));
    setFilters(filters.flatMap(moved));
  }
  const goTo = (axis: Axis, at: number) => focus(axis === 'row' ? onScreen(at) : 0, axis === 'column' ? at : 0);
  function addRow() {
    update((node) => node.addRow(), HISTORY_PUSH_TAG);
    // A new row is empty, so a filter would hide it. Sorting puts empty cells last.
    if (filtered.length) setFilters([]);
    focus(rows.length + 1, 0);
  }
  function addColumn() {
    update((node) => node.addColumn(), HISTORY_PUSH_TAG);
    focus(0, headers.length);
  }
  function openMenu(event: MouseEvent | KeyboardEvent, axis: Axis, at: number, view?: 'filter') {
    if (!editable && axis === 'row') return;
    event.preventDefault();
    event.stopPropagation();
    range.clear();
    const box = event.currentTarget.getBoundingClientRect();
    setTarget({ axis, at, x: box.left, y: box.bottom, view });
  }

  function grip(axis: Axis, at: number) {
    const isRow = axis === 'row', isFixed = isRow && isChanged;
    const name = isRow ? (at ? t('rowNumber', { number: at }) : t('headingRow')) : nameOf(at);
    return (
      <button type="button" className={`grip ${axis}-grip`} draggable={!isFixed} tabIndex={(isRow ? onScreen(at) === current[0] : at === current[1]) ? 0 : -1}
        aria-label={t('actionsFor', { name })} title={isFixed ? t('sortedRowsStay') : t('dragToMove', { name })}
        onClick={(event) => openMenu(event, axis, at)} onContextMenu={(event) => openMenu(event, axis, at)}
        onDragStart={(event) => {
          range.clear();
          setDrag({ axis, from: at, over: at });
          event.dataTransfer.effectAllowed = 'move';
          event.dataTransfer.setData(DRAG_TYPE, axis);
          event.dataTransfer.setDragImage(event.currentTarget.closest(isRow ? 'tr' : 'th')!, 8, 8);
          event.stopPropagation();
        }}
        onDragEnd={() => setDrag(null)}
        onKeyDown={(event) => {
          const step = event.key === (isRow ? 'ArrowUp' : 'ArrowLeft') ? -1 : event.key === (isRow ? 'ArrowDown' : 'ArrowRight') ? 1 : 0;
          const to = at + step;
          if (!event.altKey || !step || isFixed) return;
          event.preventDefault();
          event.stopPropagation();
          if (to < 0 || to >= (isRow ? rows.length + 1 : headers.length)) return;
          edit(axis, at, 'move', to);
          requestAnimationFrame(() => host.current?.querySelector<HTMLElement>(`[data-pos="${isRow ? `${to}:0` : `0:${to}`}"] .${axis}-grip`)?.focus());
        }}>
        {isRow ? <GripVertical aria-hidden /> : <GripHorizontal aria-hidden />}
      </button>
    );
  }

  function resize(event: ReactPointerEvent<HTMLSpanElement>, column: number) {
    if (event.button !== 0) return;
    event.preventDefault();
    event.stopPropagation();
    range.clear();
    const control = event.currentTarget, from = event.clientX;
    const widths = Array.from(table.current!.rows[0]!.cells, (cell) => Math.round(cell.getBoundingClientRect().width));
    let next = widths;
    const stop = new AbortController(), { signal } = stop;
    control.setPointerCapture(event.pointerId);
    control.addEventListener('pointermove', (move: PointerEvent) => {
      next = widths.with(column, Math.max(64, Math.min(1200, widths[column]! + Math.round(move.clientX - from))));
      setSizing(next);
    }, { signal });
    const end = () => {
      stop.abort();
      setSizing(null);
    };
    control.addEventListener('pointerup', () => {
      if (next !== widths) update((node) => next.forEach((width, at) => setFormat(node, 'column', at, { width })));
      end();
    }, { signal });
    control.addEventListener('lostpointercapture', end, { signal });
  }

  const optionActions = (column: number): OptionActions => ({
    add: (label) => update((node) => void addOption(node, column, label)),
    rename: (from, to) => update((node) => renameOption(node, column, from, to)),
    color: (label, color) => update((node) => colorOption(node, column, label, color)),
    remove: (label) => update((node) => removeOption(node, column, label)),
    toText: () => update((node) => setKind(node, column, 'text')),
  });

  /** `row` is where the cell is on screen, `at` where it is in the table. */
  function cell(value: string, row: number, column: number, at: number) {
    const Tag = row ? 'td' : 'th', format = style.column[column] ?? {}, rowFormat = style.row[at] ?? {};
    const text = rowFormat.text ?? format.text, background = rowFormat.background ?? format.background;
    const chosen = range.range, isIn = chosen && row >= chosen.top && row <= chosen.bottom && column >= chosen.left && column <= chosen.right;
    const edges = isIn ? (row === chosen.top ? 'T' : '') + (row === chosen.bottom ? 'B' : '') + (column === chosen.left ? 'L' : '') + (column === chosen.right ? 'R' : '') : undefined;
    const drop = drag && drag.from !== drag.over && drag.over === (drag.axis === 'row' ? at : column) ? (drag.axis === 'row' ? (drag.from < drag.over ? 'B' : 'T') : drag.from < drag.over ? 'R' : 'L') : undefined;
    const put = (node: TableNode, next: string) => (row ? node.setCell(at - 1, column, next) : node.setHeader(column, next));
    const direction = !row && sorted?.column === column ? sorted.direction : null, isFiltered = !row && filtered.some((filter) => filter.column === column);
    const props: CellProps = {
      value, row, column, format, editable, ranged: !!chosen, options: optionActions(column),
      editing: writing?.row === row && writing.column === column ? writing.at : null,
      onFocus: () => setCurrent([row, column]),
      onEdit: (cursor) => setWriting((before) => (cursor !== null ? { row, column, at: cursor } : before?.row === row && before.column === column ? null : before)),
      onType: (next) => {
        const now = performance.now(), name = `${at}:${column}`, goesOn = typed.current.cell === name && now - typed.current.at < PAUSE;
        typed.current = { cell: name, at: now };
        update((node) => put(node, next), goesOn ? HISTORY_MERGE_TAG : HISTORY_PUSH_TAG);
      },
      onChange: (next) => update((node) => put(node, next), HISTORY_PUSH_TAG),
      onPick: (label) => update((node) => put(node, label && (addOption(node, column, label)?.label ?? label)), HISTORY_PUSH_TAG),
      onMenu: (event) => openMenu(event, row ? 'row' : 'column', row ? at : column),
      onTab: (back) => {
        const next = row * headers.length + column + (back ? -1 : 1);
        if (next < 0 || next >= cells.length * headers.length) return false;
        focus(Math.floor(next / headers.length), next % headers.length);
        return true;
      },
      onMove: (down, right) => focusShown(Math.max(0, Math.min(cells.length - 1, row + down)), Math.max(0, Math.min(headers.length - 1, column + right))),
      onDown: () => (row + 1 < cells.length ? focus(row + 1, column) : (setWriting(null), focusShown(row, column))),
    };
    return (
      <Tag key={column} data-pos={`${row}:${column}`} scope={row ? undefined : 'col'} data-in={isIn || undefined} data-edges={edges ?? drop} data-kind={row ? format.kind : undefined}
        data-target={(target?.axis === 'column' && target.at === column) || undefined}
        style={{ textAlign: format.align, color: text && ink(text), background: background && tint(background) }}
        onContextMenu={row ? undefined : (event) => openMenu(event, 'column', column)}
        onDragOver={(event) => {
          if (!drag) return;
          event.preventDefault();
          event.stopPropagation();
          event.dataTransfer.dropEffect = 'move';
          const over = drag.axis === 'row' ? at : column;
          if (over !== drag.over) setDrag({ ...drag, over });
        }}
        onDrop={(event) => {
          if (!drag) return;
          event.preventDefault();
          event.stopPropagation();
          setDrag(null);
          const to = drag.axis === 'row' ? at : column;
          if (to !== drag.from) edit(drag.axis, drag.from, 'move', to);
        }}>
        {editable && !column && grip('row', at)}
        {editable && !row && grip('column', column)}
        <Cell {...props} />
        {!row && (
          <button type="button" className="column-menu" data-on={!!direction || isFiltered || undefined} aria-label={t('actionsFor', { name: nameOf(column) })} title={t('columnActions')} onClick={(event) => openMenu(event, 'column', column)}>
            {direction === 'up' ? <ArrowUp aria-hidden /> : direction === 'down' ? <ArrowDown aria-hidden /> : isFiltered ? <ListFilter aria-hidden /> : <ChevronDown aria-hidden />}
          </button>
        )}
        {editable && !row && <span role="separator" aria-orientation="vertical" className="resizer" onPointerDown={(event) => resize(event, column)} />}
      </Tag>
    );
  }

  const widths = sizing ?? (style.column.some((column) => column.width) ? headers.map((_, column) => style.column[column]?.width ?? DEFAULT_WIDTH) : null);
  const line = (at: number) => ({ 'data-target': (target?.axis === 'row' && target.at === at) || undefined });
  return (
    <div ref={host} tabIndex={-1} className="table-block" contentEditable={false} data-menu={menu || isSelected || undefined} data-table={nodeKey} {...range.events}
      onFocus={(event) => {
        setInside(true);
        range.events.onFocus?.(event);
      }}
      onBlur={(event) => {
        if (!event.currentTarget.contains(event.relatedTarget)) setInside(false);
        range.events.onBlur?.(event);
      }}
      onKeyDown={(event) => {
        // The page undoes the cells, not the field in one of them.
        if (event.metaKey && event.key.toLowerCase() === 'z' && host.current?.contains(event.target as Node)) {
          event.preventDefault();
          event.stopPropagation();
          editor.dispatchCommand(event.shiftKey ? REDO_COMMAND : UNDO_COMMAND, undefined);
        } else if (event.metaKey && !event.shiftKey && !event.ctrlKey && MARK_KEYS[event.key.toLowerCase()] && writtenCell()) {
          event.preventDefault();
          event.stopPropagation();
          toggleMark(editor, MARK_KEYS[event.key.toLowerCase()]!);
        } else if (event.key === 'Escape' && (event.target as Element).matches('[data-shown]')) {
          // Back to the page, with the table selected, so that the arrow keys go on from it.
          event.preventDefault();
          event.stopPropagation();
          editor.getRootElement()?.focus({ preventScroll: true });
          select(true);
        } else range.events.onKeyDown?.(event);
      }}>
      {editable && (
        <Menu open={menu} onOpenChange={setMenu}>
          <MenuTrigger asChild><button type="button" className="table-handle" aria-label={t('tableActions')} title={t('tableActions')}><GripVertical aria-hidden /></button></MenuTrigger>
          <MenuContent>
            <MenuItem onSelect={() => update(fitColumns)}>{t('fitToWidth')}</MenuItem>
            <MenuCheck checked={style.headerRow} onCheckedChange={(on) => update((node) => setHeaders(node, 'headerRow', on))}>{t('headingRow')}</MenuCheck>
            <MenuCheck checked={style.headerColumn} onCheckedChange={(on) => update((node) => setHeaders(node, 'headerColumn', on))}>{t('headingColumn')}</MenuCheck>
            <MenuInside name={t('showAs')}><ChartChoices kind={chart?.kind} onChoose={(kind) => update((node) => setChart(node, kind && { ...chart, kind }))} /></MenuInside>
            <MenuSeparator />
            <MenuItem onSelect={() => update((node) => void node.getPreviousSibling()?.insertBefore(node), HISTORY_PUSH_TAG)}>{t('moveUp')}</MenuItem>
            <MenuItem onSelect={() => update((node) => void node.getNextSibling()?.insertAfter(node), HISTORY_PUSH_TAG)}>{t('moveDown')}</MenuItem>
            <MenuItem disabled={!isOpen || rows.length >= ROWS} onSelect={addRow}>{t('addRow')}</MenuItem>
            <MenuItem disabled={!isOpen || headers.length >= COLUMNS} onSelect={addColumn}>{t('addColumn')}</MenuItem>
            <MenuSeparator />
            <MenuItem onSelect={() => update((node) => {
              node.selectNext();
              node.remove();
            }, HISTORY_PUSH_TAG)}>{t('deleteTable')}</MenuItem>
          </MenuContent>
        </Menu>
      )}
      {chart && <ChartView kind={chart.kind} headers={headers} rows={cells.slice(1)} columns={style.column} isOpen={isOpen} onOpen={showTable} />}
      {isChanged && (
        <div className="view-bar" role="group" aria-label={t('sortAndFilters')}>
          {sorted && (
            <span className="chip">
              <button type="button" title={t('reverseOrder')} onClick={() => changeView({ sort: { ...sorted, direction: sorted.direction === 'up' ? 'down' : 'up' } })}>
                {sorted.direction === 'up' ? <ArrowUp aria-hidden /> : <ArrowDown aria-hidden />}<span>{nameOf(sorted.column)}: {sortText(style.column[sorted.column]?.kind ?? 'text', sorted.direction)}</span>
              </button>
              <button type="button" aria-label={t('clearSort')} title={t('clearSort')} onClick={() => changeView({ sort: null })}><X aria-hidden /></button>
            </span>
          )}
          {filtered.map((filter) => (
            <span key={filter.column} className="chip">
              <button type="button" title={t('editFilter')} onClick={(event) => openMenu(event, 'column', filter.column, 'filter')}><ListFilter aria-hidden /><span>{nameOf(filter.column)}: {filterText(filter, style.column[filter.column])}</span></button>
              <button type="button" aria-label={t('clearFilter')} title={t('clearFilter')} onClick={() => setFilter(filter.column, null)}><X aria-hidden /></button>
            </span>
          ))}
          {filtered.length > 0 && <span className="count" role="status">{t('rowsShown', { shown: shown.length, count: rows.length })}</span>}
          <button type="button" className="plain" onClick={showAll}>{t('showAll')}</button>
        </div>
      )}
      {isOpen && <div className="table-part"><div className="table-scroll">
        <table ref={table} data-head={style.headerRow || undefined} data-side={style.headerColumn || undefined} style={{ width: widths ? widths.reduce((sum, width) => sum + width, 0) : '100%' }}>
          <colgroup>{headers.map((_, column) => <col key={column} style={{ width: widths?.[column] }} />)}</colgroup>
          <thead><tr {...line(0)}>{headers.map((value, column) => cell(value, 0, column, 0))}</tr></thead>
          <tbody>
            {shown.map((at, row) => <tr key={at} {...line(at + 1)}>{headers.map((_, column) => cell(rows[at]![column] ?? '', row + 1, column, at + 1))}</tr>)}
            {!shown.length && filtered.length > 0 && <tr><td colSpan={headers.length} className="no-rows">{t('noRowsMatch')}</td></tr>}
          </tbody>
        </table>
      </div>
      {editable && (
        <>
          <button type="button" className="table-edge bottom" aria-label={t('addRow')} title={t('addRow')} disabled={rows.length >= ROWS} onClick={addRow}><Plus aria-hidden /></button>
          <button type="button" className="table-edge right" aria-label={t('addColumn')} title={t('addColumn')} disabled={headers.length >= COLUMNS} onClick={addColumn}><Plus aria-hidden /></button>
        </>
      )}
      </div>}
      {target && (
        <AxisMenu key={`${target.axis}${target.at}${target.view}`} target={target} editable={editable} format={style[target.axis][target.at] ?? {}}
          isFull={target.axis === 'row' ? rows.length >= ROWS : headers.length >= COLUMNS} canDelete={(target.axis === 'row' ? rows.length + 1 : headers.length) > 1}
          onClose={(refocus) => {
            setTarget(null);
            if (refocus) focusShown(target.axis === 'row' ? onScreen(target.at) : 0, target.axis === 'column' ? target.at : 0);
          }}
          onEdit={(change) => {
            const { axis, at } = target, size = axis === 'row' ? rows.length + 1 : headers.length;
            edit(axis, at, change);
            setTarget(null);
            goTo(axis, change === 'delete' ? Math.min(at, size - 2) : at + (change === 'after' || change === 'duplicate' ? 1 : 0));
          }}
          onColor={(channel, color) => {
            update((node) => setFormat(node, target.axis, target.at, { [channel]: color }));
            setTarget(null);
            focusShown(target.axis === 'row' ? onScreen(target.at) : 0, target.axis === 'column' ? target.at : 0);
          }}
          column={target.axis === 'row' ? undefined : {
            name: nameOf(target.at),
            values: valuesIn(rows, target.at, style.column[target.at]),
            sort: sorted?.column === target.at ? sorted.direction : null,
            filter: filters.find((filter) => filter.column === target.at) ?? null,
            onSort: (direction) => changeView({ sort: direction && { column: target.at, direction } }),
            onFilter: (filter) => setFilter(target.at, filter),
            onKind: (kind) => {
              // What was chosen among one kind of values means nothing to another.
              setFilter(target.at, null);
              update((node) => setKind(node, target.at, kind));
            },
            options: optionActions(target.at),
          }} />
      )}
    </div>
  );
}
