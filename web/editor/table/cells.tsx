import { Calendar, Check, ChevronDown, Image as Picture, ImageOff, ImagePlus, Pencil, Plus, SlidersHorizontal, XCircle, type LucideIcon } from 'lucide-react';
import { useEffect, useLayoutEffect, useRef, useState, type KeyboardEvent, type MouseEvent, type ReactNode, type RefObject } from 'react';
import { isShownPicture } from '../addresses';
import { MAX_CELL, MAX_HEADING } from '../markdown/table';
import { photos, photosIn } from '../photos';
import { t } from '../texts';
import { Command, CommandEmpty, CommandGroup, CommandInput, CommandItem, CommandList } from '../ui/command';
import { Popover, PopoverContent, PopoverTrigger } from '../ui/popover';
import { Written } from '../written';
import { nextColor, OPTION_LENGTH, optionFor, OPTIONS, type Format } from './format';
import { OptionsEditor, Pill, type OptionActions } from './options';
import { checkText, dateIn, dateText, imageIn, imageText, isChecked, linkIn, linkText, numberText, today } from './values';

export type Cursor = number | 'end' | 'all';
export type CellProps = {
  value: string;
  /** On screen. Row 0 is the heading row. */
  row: number;
  column: number;
  format: Format;
  editable: boolean;
  /** Where the cursor goes when this cell is being written in. */
  editing: Cursor | null;
  /** Several cells are selected, so a click only ends that. */
  ranged: boolean;
  options: OptionActions;
  onFocus: () => void;
  onEdit: (at: Cursor | null) => void;
  onType: (text: string) => void;
  onChange: (text: string) => void;
  /** Picks an option that may not exist yet. */
  onPick: (label: string) => void;
  onMenu: (event: KeyboardEvent) => void;
  onTab: (back: boolean) => boolean;
  onMove: (rows: number, columns: number) => void;
  /** Return in a cell goes on below it. */
  onDown: () => void;
};

const place = ({ row, column }: CellProps) => (row ? t('cellPlace', { row, column: column + 1 }) : t('headingPlace', { column: column + 1 }));
const asksForMenu = (event: KeyboardEvent) => event.key === 'ContextMenu' || (event.shiftKey && event.key === 'F10');
const ARROWS: Record<string, [number, number]> = { ArrowUp: [-1, 0], ArrowDown: [1, 0], ArrowLeft: [0, -1], ArrowRight: [0, 1] };

/** What every cell answers to while nobody writes in it. */
function shownProps(cell: CellProps, shown: string, open: (event?: MouseEvent) => void) {
  if (!cell.editable) return {};
  return {
    'data-shown': '',
    tabIndex: 0,
    role: 'button',
    'aria-label': shown ? t('cellValue', { place: place(cell), value: shown }) : t('cellEmpty', { place: place(cell) }),
    onFocus: cell.onFocus,
    onClick: (event: MouseEvent) => {
      if (event.shiftKey || cell.ranged) event.preventDefault();
      // With Command held, the page opens the link.
      else if (!event.metaKey || !(event.target as Element).closest('a[href]')) open(event);
    },
    onKeyDown: (event: KeyboardEvent) => {
      if (event.target !== event.currentTarget) return;
      if (asksForMenu(event)) return cell.onMenu(event);
      if (event.metaKey || event.ctrlKey || event.altKey) return;
      if (event.key === 'Tab') {
        if (!cell.onTab(event.shiftKey)) return;
      } else if (event.key === 'Enter' || event.key === 'F2' || event.key === ' ') open();
      else if (event.key === 'Backspace' || event.key === 'Delete') {
        if (cell.value) cell.onChange('');
      } else if (ARROWS[event.key]) cell.onMove(...ARROWS[event.key]!);
      else return;
      event.preventDefault();
      event.stopPropagation();
    },
  };
}

function WritingField({ cell, isNumber }: { cell: CellProps; isNumber: boolean }) {
  const field = useRef<HTMLTextAreaElement>(null);
  useLayoutEffect(() => {
    const { length } = cell.value, at = typeof cell.editing === 'number' ? cell.editing : cell.editing === 'all' ? 0 : length;
    field.current?.focus({ preventScroll: true });
    field.current?.setSelectionRange(at, cell.editing === 'all' ? length : at);
  }, []);
  return (
    <div className="writing" data-value={`${cell.value} `}>
      <textarea ref={field} rows={1} spellCheck={!isNumber} inputMode={isNumber ? 'decimal' : undefined} aria-label={place(cell)} maxLength={cell.row ? MAX_CELL : MAX_HEADING} value={cell.value}
        onFocus={cell.onFocus}
        onBlur={() => cell.onEdit(null)}
        onContextMenu={(event) => event.stopPropagation()}
        onChange={(event) => cell.onType(event.target.value)}
        onKeyDown={(event) => {
          if (event.nativeEvent.isComposing) return;
          if (asksForMenu(event)) return cell.onMenu(event);
          if (event.key === 'Escape') {
            cell.onEdit(null);
            cell.onMove(0, 0);
          } else if (event.key === 'Tab') {
            if (!cell.onTab(event.shiftKey)) return;
          } else if (event.key === 'Enter' && !event.shiftKey) cell.onDown();
          else return;
          event.preventDefault();
          event.stopPropagation();
        }} />
    </div>
  );
}

/** Where a click lands in plain text. With formatting, what is on screen is not what is written, so the cursor goes to the end. */
function offsetIn(event: MouseEvent, value: string): number | 'end' {
  const range = document.caretRangeFromPoint?.(event.clientX, event.clientY);
  return range?.startContainer.nodeType === 3 && range.startContainer.textContent === value ? range.startOffset : 'end';
}

function TextCell(cell: CellProps) {
  const isNumber = cell.row > 0 && cell.format.kind === 'number';
  if (cell.editable && cell.editing !== null) return <WritingField cell={cell} isNumber={isNumber} />;
  return (
    <div className="cell" {...shownProps(cell, isNumber ? numberText(cell.value) : cell.value, (event) => cell.onEdit(event && !isNumber ? offsetIn(event, cell.value) : 'end'))}>
      {isNumber ? numberText(cell.value) : <Written text={cell.value} />}
    </div>
  );
}

function CheckCell(cell: CellProps) {
  const checked = isChecked(cell.value);
  const toggle = () => cell.onChange(checkText(!checked));
  return (
    <div className="cell check-cell" {...shownProps(cell, '', toggle)} role="checkbox" aria-checked={checked} aria-disabled={!cell.editable || undefined} aria-label={place(cell)}>
      <span className="check" data-checked={checked || undefined}>{checked && <Check aria-hidden />}</span>
    </div>
  );
}

/** A cell that opens a panel. */
function PanelCell({ cell, shown, hint, Icon, children, panel, className = '', onOpen, drop }: {
  cell: CellProps; shown: string; hint: string; Icon: LucideIcon; children: ReactNode; panel: (close: () => void) => ReactNode; className?: string; onOpen?: () => void;
  drop?: Record<string, unknown> & { ref: RefObject<HTMLDivElement | null> };
}) {
  const [isOpen, setOpen] = useState(false);
  const own = useRef<HTMLDivElement>(null), trigger = drop?.ref ?? own;
  if (!cell.editable) return <div className="cell">{children}</div>;
  const open = () => {
    onOpen?.();
    setOpen(true);
  };
  const close = () => {
    setOpen(false);
    requestAnimationFrame(() => trigger.current?.focus());
  };
  return (
    <Popover open={isOpen} onOpenChange={setOpen}>
      <PopoverTrigger asChild>
        <div {...drop} ref={trigger} className="cell panel-cell" {...shownProps(cell, shown, open)} aria-haspopup="dialog">
          {children || <span className="hint">{hint}</span>}
          <Icon className="cell-icon" aria-hidden />
        </div>
      </PopoverTrigger>
      <PopoverContent className={className} aria-label={place(cell)} onCloseAutoFocus={(event) => event.preventDefault()}
        onEscapeKeyDown={(event) => {
          event.preventDefault();
          close();
        }}
        onKeyDown={(event) => event.stopPropagation()}>
        {panel(close)}
      </PopoverContent>
    </Popover>
  );
}

function StatusCell(cell: CellProps) {
  const [query, setQuery] = useState('');
  const [edits, setEdits] = useState(false);
  const options = cell.format.options ?? [], value = cell.value.trim();
  const current = optionFor(options, value) ?? (value ? { label: value, color: 'gray' as const } : null);
  const typed = query.trim(), isNew = !!typed && typed.length <= OPTION_LENGTH && options.length < OPTIONS && !optionFor(options, typed);
  return (
    <PanelCell cell={cell} shown={current?.label ?? ''} hint={t('choose')} Icon={ChevronDown} className={edits ? '' : 'menu'}
      onOpen={() => {
        setQuery('');
        setEdits(false);
      }}
      panel={(close) => {
        const pick = (label: string) => {
          cell.onPick(label);
          close();
        };
        if (edits) return <OptionsEditor options={options} actions={cell.options} onBack={() => setEdits(false)} />;
        return (
          <Command label={t('chooseStatus')}>
            <CommandInput autoFocus aria-label={t('findOrAddStatus')} placeholder={t('findOrAddStatus')} value={query} onValueChange={setQuery} />
            <CommandList>
              <CommandEmpty>{t('noMatches')}</CommandEmpty>
              <CommandGroup>
                {options.map((option) => (
                  <CommandItem key={option.label} value={option.label} onSelect={() => pick(option.label)}>
                    <Pill {...option} />
                    {option.label === current?.label && <span className="menu-end"><Check aria-hidden /></span>}
                  </CommandItem>
                ))}
                {isNew && <CommandItem value={`+ ${typed}`} onSelect={() => pick(typed)}><Plus />{t('add')} <Pill label={typed} color={nextColor(options.length)} /></CommandItem>}
                {value && <CommandItem value="-" keywords={[t('clear')]} onSelect={() => pick('')}><XCircle />{t('clear')}</CommandItem>}
              </CommandGroup>
            </CommandList>
            <button type="button" className="menu-item" onClick={() => setEdits(true)}><SlidersHorizontal />{t('editOptions')}</button>
          </Command>
        );
      }}>
      {current && <Pill {...current} />}
    </PanelCell>
  );
}

function DateCell(cell: CellProps) {
  const shown = dateText(cell.value);
  return (
    <PanelCell cell={cell} shown={shown} hint={t('chooseDate')} Icon={Calendar} className="form"
      panel={(close) => {
        const pick = (text: string) => {
          cell.onChange(text);
          close();
        };
        return (
          <>
            <label>{t('date')}
              {/* Typing a date passes through dates that are not meant yet, so only Done closes this. */}
              <input className="field" type="date" autoFocus value={dateIn(cell.value) ? cell.value.trim() : ''} onChange={(event) => event.target.value && cell.onChange(event.target.value)}
                onKeyDown={(event) => event.key === 'Enter' && close()} />
            </label>
            <div className="form-buttons">
              <button type="button" onClick={() => pick(today())}>{t('today')}</button>
              {cell.value.trim() && <button type="button" onClick={() => pick('')}>{t('clear')}</button>}
              <button type="button" className="main" onClick={close}>{t('finish')}</button>
            </div>
          </>
        );
      }}>
      {shown && <span>{shown}</span>}
    </PanelCell>
  );
}

function AddressForm({ cell, address, label, labels, save, close, children }: {
  cell: CellProps; address: string; label: string; labels: { address: string; label: string; wrong: string }; save: (label: string, address: string) => string; close: () => void; children?: ReactNode;
}) {
  const [url, setUrl] = useState(address), [name, setName] = useState(label), [isWrong, setWrong] = useState(false);
  return (
    <form
      onSubmit={(event) => {
        event.preventDefault();
        const text = url.trim() ? save(name, url) : '';
        if (url.trim() && !text) return setWrong(true);
        cell.onChange(text);
        close();
      }}>
      {children}
      <label>{labels.address}
        <input className="field" autoFocus spellCheck={false} value={url} aria-invalid={isWrong || undefined}
          onChange={(event) => {
            setUrl(event.target.value);
            setWrong(false);
          }} />
      </label>
      <label>{labels.label}<input className="field" value={name} onChange={(event) => setName(event.target.value)} /></label>
      {isWrong && <p className="wrong" role="alert">{labels.wrong}</p>}
      <div className="form-buttons">
        {cell.value.trim() && (
          <button type="button"
            onClick={() => {
              cell.onChange('');
              close();
            }}>{t('clear')}</button>
        )}
        <button type="submit" className="main">{t('finish')}</button>
      </div>
    </form>
  );
}

function LinkCell(cell: CellProps) {
  const link = linkIn(cell.value), shown = link?.label ?? cell.value.trim();
  return (
    <PanelCell cell={cell} shown={shown} hint={t('addLink')} Icon={Pencil} className="form"
      panel={(close) => (
        <AddressForm cell={cell} address={link?.url ?? cell.value.trim()} label={cell.value.trim().startsWith('[') ? shown : ''} save={linkText} close={close}
          labels={{ address: t('address'), label: t('linkText'), wrong: t('wrongAddress') }} />
      )}>
      {link ? <a href={link.url}>{shown}</a> : shown && <span>{shown}</span>}
    </PanelCell>
  );
}

function ImageCell(cell: CellProps) {
  const image = imageIn(cell.value), shown = image ? image.alt || t('photo') : cell.value.trim();
  const [isMissing, setMissing] = useState(false), [isBusy, setBusy] = useState(false), [isOver, setOver] = useState(false);
  const ref = useRef<HTMLDivElement>(null);
  useEffect(() => setMissing(false), [image?.src]);

  async function take(read: () => Promise<{ src: string; alt?: string }[]>) {
    setBusy(true);
    const [photo] = await read();
    setBusy(false);
    if (photo) cell.onChange(imageText(photo.alt ?? image?.alt ?? '', photo.src));
    return !!photo;
  }
  const save = (event: { preventDefault: () => void; stopPropagation: () => void }, data: DataTransfer | null) => {
    const files = photosIn(data);
    setOver(false);
    if (!photos.canSave || !files.length) return;
    event.preventDefault();
    event.stopPropagation();
    void take(() => photos.save(files.slice(0, 1)));
  };
  const drop = {
    ref,
    'data-over': isOver || undefined,
    'data-photo-target': '',
    onDragOver: (event: React.DragEvent) => {
      if (!photos.canSave || !event.dataTransfer.types.includes('Files')) return;
      event.preventDefault();
      setOver(true);
    },
    onDragLeave: () => setOver(false),
    onDrop: (event: React.DragEvent) => save(event, event.dataTransfer),
    onPaste: (event: React.ClipboardEvent) => save(event, event.clipboardData),
  };
  return (
    <PanelCell cell={cell} shown={shown} hint={t('addPhoto')} Icon={Picture} className="form" drop={drop}
      panel={(close) => (
        <AddressForm key={image?.src} cell={cell} address={image?.src ?? cell.value.trim()} label={image?.alt ?? ''} save={imageText} close={close}
          labels={{ address: t('photoAddress'), label: t('description'), wrong: t('wrongPhotoAddress') }}>
          {photos.canSave && (
            <button type="button" className="wide" disabled={isBusy} onClick={() => void take(photos.pick).then((taken) => taken && close())}><ImagePlus />{t('choosePhoto')}</button>
          )}
        </AddressForm>
      )}>
      {isBusy ? <span className="hint" data-on>{t('addingPhoto')}</span>
        : image && isShownPicture(image.src) && !isMissing ? <><img src={image.src} alt={image.alt} draggable={false} onError={() => setMissing(true)} />{image.alt && <span>{image.alt}</span>}</>
          : image ? <><ImageOff className="missing" aria-hidden /><span>{image.alt || t('photoMissing')}</span></>
            : shown && <span>{shown}</span>}
    </PanelCell>
  );
}

export function Cell(cell: CellProps) {
  switch (cell.row ? cell.format.kind : 'text') {
    case 'checkbox': return <CheckCell {...cell} />;
    case 'status': return <StatusCell {...cell} />;
    case 'date': return <DateCell {...cell} />;
    case 'link': return <LinkCell {...cell} />;
    case 'image': return <ImageCell {...cell} />;
    default: return <TextCell {...cell} />;
  }
}
