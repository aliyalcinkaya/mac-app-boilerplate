import { ArrowLeft, Plus, X } from 'lucide-react';
import { useEffect, useRef, useState } from 'react';
import { t } from '../texts';
import { COLORS, ink, OPTION_LENGTH, OPTIONS, tint, type Color, type Option } from './format';

export function Pill({ label, color }: Option) {
  return (
    <span className="pill" title={label} style={{ color: ink(color), background: tint(color) }}>
      <span className="dot" aria-hidden />
      <span>{label}</span>
    </span>
  );
}

export type OptionActions = {
  add: (label: string) => void;
  rename: (from: string, to: string) => void;
  color: (label: string, color: Color) => void;
  remove: (label: string) => void;
  toText: () => void;
};

function OptionRow({ option, picks, onPick, actions }: { option: Option; picks: boolean; onPick: (on: boolean) => void; actions: OptionActions }) {
  const [draft, setDraft] = useState(option.label);
  useEffect(() => setDraft(option.label), [option.label]);
  const save = () => {
    if (draft.trim() && draft.trim() !== option.label) actions.rename(option.label, draft);
    // A name that is taken or empty goes back to what it was.
    setDraft(option.label);
  };
  return (
    <>
      <div className="option">
        <button type="button" className="swatch" aria-label={t('colorOf', { name: option.label })} title={t('color')} aria-expanded={picks}
          style={{ color: ink(option.color), background: tint(option.color) }} onClick={() => onPick(!picks)}>
          <span className="dot" aria-hidden />
        </button>
        <input className="field" aria-label={t('rename', { name: option.label })} maxLength={OPTION_LENGTH} value={draft} onChange={(event) => setDraft(event.target.value)} onBlur={save}
          onKeyDown={(event) => {
            if (event.nativeEvent.isComposing || (event.key !== 'Enter' && event.key !== 'Escape')) return;
            event.preventDefault();
            event.stopPropagation();
            if (event.key === 'Enter') save();
            else setDraft(option.label);
          }} />
        <button type="button" className="icon" aria-label={t('remove', { name: option.label })} title={t('remove', { name: option.label })} onClick={() => actions.remove(option.label)}><X /></button>
      </div>
      {picks && (
        <div className="swatches" role="group" aria-label={t('colorOf', { name: option.label })}>
          {COLORS.map((color) => (
            <button key={color} type="button" className="swatch" aria-label={t(color)} title={t(color)} aria-pressed={option.color === color}
              style={{ color: ink(color), background: tint(color) }}
              onClick={() => {
                actions.color(option.label, color);
                onPick(false);
              }}>
              <span className="dot" aria-hidden />
            </button>
          ))}
        </div>
      )}
    </>
  );
}

/** The names and colors a status column offers. */
export function OptionsEditor({ options, actions, onBack }: { options: readonly Option[]; actions: OptionActions; onBack: () => void }) {
  const [label, setLabel] = useState('');
  const [picks, setPicks] = useState('');
  const field = useRef<HTMLInputElement>(null);
  const isFull = options.length >= OPTIONS;
  useEffect(() => field.current?.focus(), []);
  const add = () => {
    if (!label.trim() || isFull) return;
    actions.add(label);
    setLabel('');
  };
  return (
    <div className="options">
      <button type="button" className="back" onClick={onBack}><ArrowLeft />{t('statusOptions')}</button>
      <div className="options-list">
        {options.map((option) => (
          <OptionRow key={option.label} option={option} picks={picks === option.label} onPick={(on) => setPicks(on ? option.label : '')} actions={actions} />
        ))}
        {!options.length && <p className="menu-empty">{t('noOptions')}</p>}
      </div>
      <div className="option">
        <input ref={field} className="field" aria-label={t('addOption')} placeholder={isFull ? t('optionsFull', { count: OPTIONS }) : t('addOption')} maxLength={OPTION_LENGTH} disabled={isFull}
          value={label} onChange={(event) => setLabel(event.target.value)}
          onKeyDown={(event) => {
            if (event.key !== 'Enter' || event.nativeEvent.isComposing) return;
            event.preventDefault();
            add();
          }} />
        <button type="button" className="icon" aria-label={t('addOption')} title={t('addOption')} disabled={isFull || !label.trim()} onClick={add}><Plus /></button>
      </div>
      <button type="button" className="menu-item" onClick={actions.toText}>{t('useAsText')}</button>
    </div>
  );
}
