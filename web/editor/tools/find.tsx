import type { LexicalEditor } from 'lexical';
import { ChevronDown, ChevronUp, X } from 'lucide-react';
import { useEffect, useImperativeHandle, useRef, useState, type Ref } from 'react';
import { t } from '../texts';
import { paint } from './paint';
import { matchesIn, reveal } from './search';

export type Finder = { open: (text?: string) => void; step: (by: 1 | -1) => void; close: () => void };

export function FindBar({ editor, ref }: { editor: LexicalEditor; ref: Ref<Finder> }) {
  const [isOpen, setOpen] = useState(false);
  const [query, setQuery] = useState('');
  const [place, setPlace] = useState({ at: -1, count: 0 });
  const field = useRef<HTMLInputElement>(null);
  const found = useRef<Range[]>([]);

  function show(at: number) {
    const ranges = found.current, range = ranges[at];
    paint('found', ranges);
    paint('current', range ? [range] : []);
    setPlace({ at, count: ranges.length });
    if (range) reveal(range);
  }
  /** `from` is what was shown before, so that writing in the page keeps the place. */
  function search(text: string, from: number, scrolls: boolean) {
    const root = editor.getRootElement();
    found.current = root ? matchesIn(root, text) : [];
    const at = found.current.length ? Math.min(Math.max(from, 0), found.current.length - 1) : -1;
    if (scrolls) return show(at);
    paint('found', found.current);
    paint('current', at < 0 ? [] : [found.current[at]!]);
    setPlace({ at, count: found.current.length });
  }
  function step(by: 1 | -1) {
    if (!query) return open();
    const count = found.current.length;
    if (!isOpen) {
      setOpen(true);
      search(query, place.at + by, true);
    } else if (count) show((place.at + by + count) % count);
  }
  function open(text?: string) {
    const wanted = text || query;
    setOpen(true);
    setQuery(wanted);
    search(wanted, 0, !!wanted);
    // What was looked for before is typed over.
    field.current?.select();
  }
  function close() {
    if (!isOpen) return;
    const range = found.current[place.at];
    setOpen(false);
    paint('found', []);
    paint('current', []);
    // The match stays selected, ready to be typed over.
    editor.getRootElement()?.focus({ preventScroll: true });
    if (range?.startContainer.isConnected && !range.startContainer.parentElement!.closest('[contenteditable="false"]')) getSelection()?.setBaseAndExtent(range.startContainer, range.startOffset, range.endContainer, range.endOffset);
  }
  useImperativeHandle(ref, () => ({ open, step, close }));

  useEffect(() => {
    if (!isOpen) return;
    let timer = 0;
    const stop = editor.registerUpdateListener(({ dirtyElements, dirtyLeaves }) => {
      if (!dirtyElements.size && !dirtyLeaves.size) return;
      clearTimeout(timer);
      timer = window.setTimeout(() => search(query, place.at, false), 150);
    });
    return () => {
      clearTimeout(timer);
      stop();
    };
  }, [editor, isOpen, query, place.at]);

  if (!isOpen) return null;
  const isNone = !!query && !place.count;
  return (
    <div className="find" role="search">
      <input ref={field} className="field" autoFocus aria-label={t('find')} placeholder={t('find')} spellCheck={false} value={query} onFocus={(event) => event.target.select()} aria-invalid={isNone || undefined}
        onChange={(event) => {
          setQuery(event.target.value);
          search(event.target.value, 0, true);
        }}
        onKeyDown={(event) => {
          if (event.nativeEvent.isComposing || (event.key !== 'Enter' && event.key !== 'Escape')) return;
          event.preventDefault();
          if (event.key === 'Escape') close();
          else step(event.shiftKey ? -1 : 1);
        }} />
      <span className="count" role="status">{query && (isNone ? t('noMatches') : t('matchOf', { number: place.at + 1, count: place.count }))}</span>
      <button type="button" className="tool" aria-label={t('findPrevious')} title={t('findPrevious')} disabled={!place.count} onClick={() => step(-1)}><ChevronUp aria-hidden /></button>
      <button type="button" className="tool" aria-label={t('findNext')} title={t('findNext')} disabled={!place.count} onClick={() => step(1)}><ChevronDown aria-hidden /></button>
      <button type="button" className="tool" aria-label={t('closeFind')} title={t('closeFind')} onClick={close}><X aria-hidden /></button>
    </div>
  );
}
