import { useLexicalComposerContext } from '@lexical/react/LexicalComposerContext';
import { $getSelection, $isRangeSelection, $setSelection, COMMAND_PRIORITY_EDITOR, type RangeSelection } from 'lexical';
import { FolderOpen } from 'lucide-react';
import { useEffect, useRef, useState } from 'react';
import { ADD_VIDEO } from '../actions';
import { completeAddress, webVideo } from '../addresses';
import { choosePhotos, insertPhotos } from '../blocks/image';
import { photos } from '../photos';
import { t } from '../texts';
import { Popover, PopoverAnchor, PopoverContent } from '../ui/popover';
import { cursorBox } from './link';

/** Asks for the address of a video, or for a file. */
export function VideoForm() {
  const [editor] = useLexicalComposerContext();
  const [place, setPlace] = useState<{ selection: RangeSelection | null } | null>(null);
  const [typed, setTyped] = useState('');
  const [isWrong, setWrong] = useState(false);
  const anchor = useRef({ getBoundingClientRect: () => new DOMRect() });

  useEffect(() => editor.registerCommand(ADD_VIDEO, () => {
    if (!editor.isEditable()) return true;
    const selection = $getSelection(), range = $isRangeSelection(selection) ? selection : null, box = cursorBox(editor, range);
    anchor.current = { getBoundingClientRect: () => box };
    setTyped('');
    setWrong(false);
    setPlace({ selection: range?.clone() ?? null });
    return true;
  }, COMMAND_PRIORITY_EDITOR), [editor]);

  function close() {
    const selection = place?.selection;
    setPlace(null);
    if (selection) editor.update(() => $setSelection(selection.clone()), { discrete: true });
    editor.focus();
  }
  return (
    <Popover open={!!place} onOpenChange={(open) => !open && close()}>
      <PopoverAnchor virtualRef={anchor} />
      <PopoverContent className="form" aria-label={t('video')} onCloseAutoFocus={(event) => event.preventDefault()}>
        <form onSubmit={(event) => {
          event.preventDefault();
          if (!typed.trim()) return close();
          const src = completeAddress(typed);
          if (!src || !webVideo(src)) return setWrong(true);
          close();
          insertPhotos(editor, [{ src }]);
        }}>
          <label>{t('videoAddress')}
            <input className="field" autoFocus spellCheck={false} placeholder="youtube.com/watch?v=…" value={typed} aria-invalid={isWrong || undefined}
              onChange={(event) => {
                setTyped(event.target.value);
                setWrong(false);
              }} />
          </label>
          {isWrong && <p className="wrong" role="alert">{t('wrongVideo')}</p>}
          <div className="form-buttons">
            {photos.canSave && <button type="button" className="form-file" onClick={() => {
              close();
              void choosePhotos(editor, 'video');
            }}><FolderOpen aria-hidden />{t('chooseFile')}</button>}
            <button type="submit" className="main">{t('add')}</button>
          </div>
        </form>
      </PopoverContent>
    </Popover>
  );
}
