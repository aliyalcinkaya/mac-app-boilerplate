import {
  AlignLeft, ArrowDown, ArrowLeft, ArrowRight, ArrowUp, Calendar, Check, ChevronRight, Columns3, Copy, Hash, Image as Picture, Link2, ListFilter, PaintRoller, SlidersHorizontal, SquareCheck, Tag, Trash2,
  XCircle, type LucideIcon,
} from 'lucide-react';
import { useEffect, useRef, useState } from 'react';
import { t } from '../texts';
import { Command, CommandEmpty, CommandGroup, CommandInput, CommandItem, CommandList, CommandSeparator } from '../ui/command';
import { Popover, PopoverAnchor, PopoverContent } from '../ui/popover';
import { COLORS, ink, kindText, optionFor, tint, type Axis, type Color, type Edit, type Format } from './format';
import { OptionsEditor, Pill, type OptionActions } from './options';
import { EMPTY, filterText, sortText, type Direction, type Filter } from './sorting';
import { KINDS, type Kind } from './values';

const KIND_ICONS: Record<Kind, LucideIcon> = { text: AlignLeft, status: Tag, checkbox: SquareCheck, number: Hash, date: Calendar, link: Link2, image: Picture };

export type Target = { axis: Axis; at: number; x: number; y: number; view?: 'filter' };
export type ColumnControls = {
  name: string;
  /** What the column holds, for choosing among it. */
  values: string[];
  sort: Direction | null;
  filter: Filter | null;
  onSort: (direction: Direction | null) => void;
  onFilter: (filter: Filter | null) => void;
  onKind: (kind: Kind) => void;
  options: OptionActions;
};

function Choice({ checked, onClick, children }: { checked: boolean; onClick: () => void; children: React.ReactNode }) {
  return (
    <button type="button" role="checkbox" aria-checked={checked} className="menu-item" onClick={onClick}>
      <span className="check" data-checked={checked || undefined}>{checked && <Check aria-hidden />}</span>
      {children}
    </button>
  );
}

function FilterPanel({ column, format, controls, onBack }: { column: number; format: Format; controls: ColumnControls; onBack: () => void }) {
  const { filter, onFilter, name } = controls;
  const [query, setQuery] = useState('');
  // Kept here, so that the field stays as typed while it is still empty or only spaces.
  const [text, setText] = useState(filter?.kind === 'contains' ? filter.text : '');
  const mode = filter?.kind === 'empty' || filter?.kind === 'filled' ? filter.kind : 'contains';
  const chosen = filter?.kind === 'values' ? filter.values : [];
  const panel = useRef<HTMLDivElement>(null);
  useEffect(() => (panel.current?.querySelector('input') ?? panel.current)?.focus(), [mode]);

  const contains = (typed: string) => {
    setText(typed);
    onFilter(typed.trim() ? { column, kind: 'contains', text: typed } : null);
  };
  const toggle = (value: string) => {
    const values = chosen.includes(value) ? chosen.filter((one) => one !== value) : [...chosen, value];
    onFilter(values.length ? { column, kind: 'values', values } : null);
  };
  const shownName = (value: string) => value || t('emptyValue');
  return (
    <div ref={panel} tabIndex={-1} className="filter">
      <div className="filter-top">
        <button type="button" className="back" onClick={onBack}><ArrowLeft /><span>{t('filterColumn', { name })}</span></button>
        {filter && <button type="button" className="plain" onClick={() => { setText(''); onFilter(null); }}>{t('clear')}</button>}
      </div>
      {format.kind === 'status' ? (
        <>
          {controls.values.length > 5 && <input className="field" aria-label={t('find')} placeholder={t('find')} value={query} onChange={(event) => setQuery(event.target.value)} />}
          <div className="options-list" role="group" aria-label={t('filterColumn', { name })}>
            {controls.values.filter((value) => shownName(value).toLowerCase().includes(query.trim().toLowerCase())).map((value) => (
              <Choice key={value} checked={chosen.includes(value)} onClick={() => toggle(value)}>
                {value === EMPTY ? <span>{shownName(value)}</span> : <Pill {...(optionFor(format.options, value) ?? { label: value, color: 'gray' })} />}
              </Choice>
            ))}
          </div>
        </>
      ) : format.kind === 'checkbox' ? (
        <div role="group" aria-label={t('filterColumn', { name })}>
          {[true, false].map((checked) => {
            const isOn = filter?.kind === 'checkbox' && filter.checked === checked;
            return <Choice key={String(checked)} checked={isOn} onClick={() => onFilter(isOn ? null : { column, kind: 'checkbox', checked })}>{t(checked ? 'checked' : 'unchecked')}</Choice>;
          })}
        </div>
      ) : (
        <>
          <div className="segments" role="group" aria-label={t('filter')}>
            {(['contains', 'empty', 'filled'] as const).map((kind) => (
              <button key={kind} type="button" aria-pressed={mode === kind} onClick={() => (kind === 'contains' ? contains(text) : onFilter({ column, kind }))}>
                {t(kind === 'contains' ? 'contains' : kind === 'empty' ? 'isEmpty' : 'isNotEmpty')}
              </button>
            ))}
          </div>
          {mode === 'contains' && <input className="field" aria-label={t('contains')} placeholder={t('contains')} value={text} onChange={(event) => contains(event.target.value)} />}
        </>
      )}
    </div>
  );
}

type View = 'start' | 'kind' | 'options' | 'color' | 'filter';

/** Everything that can be done with a row or a column. A page that cannot be edited can still sort and filter. */
export function AxisMenu({ target, editable, format, column, isFull, canDelete, onClose, onEdit, onColor }: {
  target: Target;
  editable: boolean;
  format: Format;
  column?: ColumnControls;
  isFull: boolean;
  canDelete: boolean;
  /** `refocus` puts the cursor back into the table. */
  onClose: (refocus: boolean) => void;
  onEdit: (edit: Edit) => void;
  onColor: (channel: 'text' | 'background', color: Color | undefined) => void;
}) {
  const start: View = target.view ?? 'start';
  const [view, setView] = useState<View>(start);
  const [query, setQuery] = useState('');
  const search = useRef<HTMLInputElement>(null);
  const anchor = useRef({ getBoundingClientRect: () => new DOMRect(target.x, target.y, 1, 1) });
  const isRow = target.axis === 'row';
  const show = (next: View) => {
    setView(next);
    setQuery('');
    requestAnimationFrame(() => search.current?.focus());
  };
  const finish = (action: () => void) => () => {
    action();
    onClose(true);
  };
  const item = (name: string, Icon: LucideIcon, onSelect: () => void, end?: React.ReactNode, disabled = false) => (
    <CommandItem key={name} value={name} disabled={disabled} onSelect={onSelect}><Icon /><span>{name}</span>{end && <span className="menu-end">{end}</span>}</CommandItem>
  );
  const names: Record<View, string> = { start: t(isRow ? 'rowActions' : 'columnActions'), kind: t('columnType'), options: t('statusOptions'), color: t('color'), filter: t('filter') };
  const isForm = view === 'options' || view === 'filter';
  return (
    <Popover open onOpenChange={(open) => !open && onClose(false)}>
      <PopoverAnchor virtualRef={anchor} />
      <PopoverContent aria-label={names[view]} className={isForm ? '' : 'menu'}
        onOpenAutoFocus={(event) => {
          event.preventDefault();
          if (!isForm) search.current?.focus();
        }}
        onCloseAutoFocus={(event) => event.preventDefault()}
        onEscapeKeyDown={(event) => {
          event.preventDefault();
          if (view === start) onClose(true);
          else show('start');
        }}
        onContextMenu={(event) => event.preventDefault()}
        onKeyDown={(event) => event.stopPropagation()}>
        {view === 'filter' && column ? <FilterPanel column={target.at} format={format} controls={column} onBack={() => show('start')} />
          : view === 'options' && column ? (
            <OptionsEditor options={format.options ?? []} onBack={() => show('start')} actions={{ ...column.options, toText: finish(column.options.toText) }} />
          ) : (
            <Command label={names[view]}
              onKeyDown={(event) => {
                if (!editable || isFull || view !== 'start' || !event.metaKey || event.key.toLowerCase() !== 'd') return;
                event.preventDefault();
                onEdit('duplicate');
              }}>
              {view !== 'start' && <button type="button" className="back" onClick={() => show('start')}><ArrowLeft />{names[view]}</button>}
              <CommandInput ref={search} aria-label={t('find')} placeholder={t('find')} value={query} onValueChange={setQuery} />
              <CommandList>
                <CommandEmpty>{t('noMatches')}</CommandEmpty>
                {view === 'kind' && column && (
                  <CommandGroup>
                    {KINDS.map((kind) => item(t(kindText[kind]), KIND_ICONS[kind], () => {
                      column.onKind(kind);
                      if (kind === 'status') show('options');
                      else onClose(true);
                    }, (format.kind ?? 'text') === kind && <Check />))}
                  </CommandGroup>
                )}
                {view === 'color' && (['text', 'background'] as const).map((channel) => (
                  <CommandGroup key={channel} heading={t(channel === 'text' ? 'textColor' : 'backgroundColor')}>
                    {[undefined, ...COLORS].map((color) => (
                      <CommandItem key={color ?? ''} value={`${channel} ${color ?? 'none'}`} keywords={[t(color ?? 'noColor'), t(channel === 'text' ? 'textColor' : 'backgroundColor')]} onSelect={() => onColor(channel, color)}>
                        <span className="swatch" aria-hidden style={color && (channel === 'text' ? { color: ink(color) } : { background: tint(color) })}>{channel === 'text' && 'A'}</span>
                        <span>{t(color ?? 'noColor')}</span>
                        {format[channel] === color && <Check className="menu-end" />}
                      </CommandItem>
                    ))}
                  </CommandGroup>
                ))}
                {view === 'start' && column && (
                  <CommandGroup>
                    {(['up', 'down'] as const).map((direction) => {
                      const isOn = column.sort === direction;
                      return item(sortText(format.kind ?? 'text', direction), direction === 'up' ? ArrowUp : ArrowDown, finish(() => column.onSort(isOn ? null : direction)), isOn && <Check />);
                    })}
                    {item(t('filter'), ListFilter, () => show('filter'), <>{column.filter && <span className="on">{filterText(column.filter, format)}</span>}<ChevronRight /></>)}
                  </CommandGroup>
                )}
                {view === 'start' && column && editable && <CommandSeparator />}
                {view === 'start' && editable && (
                  <CommandGroup>
                    {column && item(t('columnType'), Columns3, () => show('kind'), <>{t(kindText[format.kind ?? 'text'])}<ChevronRight /></>)}
                    {column && format.kind === 'status' && item(t('statusOptions'), SlidersHorizontal, () => show('options'), <ChevronRight />)}
                    {item(t('color'), PaintRoller, () => show('color'), <ChevronRight />)}
                    {item(t(isRow ? 'insertAbove' : 'insertLeft'), isRow ? ArrowUp : ArrowLeft, () => onEdit('before'), null, isFull)}
                    {item(t(isRow ? 'insertBelow' : 'insertRight'), isRow ? ArrowDown : ArrowRight, () => onEdit('after'), null, isFull)}
                    {item(t('duplicate'), Copy, () => onEdit('duplicate'), '⌘D', isFull)}
                    {item(t('clearContents'), XCircle, () => onEdit('clear'))}
                    {item(t('delete'), Trash2, () => onEdit('delete'), null, !canDelete)}
                  </CommandGroup>
                )}
              </CommandList>
            </Command>
          )}
      </PopoverContent>
    </Popover>
  );
}
