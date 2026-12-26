import { useLexicalComposerContext } from '@lexical/react/LexicalComposerContext';
import { $getSelection, $isParagraphNode, $isRangeSelection, $isRootOrShadowRoot, COMMAND_PRIORITY_HIGH, PASTE_COMMAND, type LexicalEditor } from 'lexical';
import { AudioLines, Film, Play } from 'lucide-react';
import { useEffect } from 'react';
import { webVideo, type WebVideo } from '../addresses';
import { send } from '../protocol';
import { t } from '../texts';

/** A film or sound of the app's own. On paper only its name is left. */
export function Player({ src, name, title, isSound, onError }: { src: string; name: string; title?: string; isSound: boolean; onError: () => void }) {
  const label = name || t(isSound ? 'sound' : 'video'), shared = { src, title, controls: true, preload: 'metadata', 'aria-label': label, onError } as const;
  return (
    <div className={isSound ? 'player sound' : 'player'}>
      <span className="player-name">{isSound ? <AudioLines aria-hidden /> : <Film aria-hidden />}{label}</span>
      {/* WebKit shows a black box before Play, unless it is asked for a moment in the film. */}
      {isSound ? <audio {...shared} /> : <video {...shared} src={`${src}#t=0.1`} playsInline />}
    </div>
  );
}

/** A video of a web site. The page never asks the network, so the app plays it in a window of its own once the person presses Play. */
export function WebVideoCard({ src, name, video }: { src: string; name: string; video: WebVideo }) {
  const label = name || t('videoOn', { site: video.site });
  return (
    <div className="video-card">
      <button type="button" className="play" aria-label={t('playVideo', { name: label })} onClick={() => send('playVideo', { url: video.player, name: label })}><Play aria-hidden /></button>
      <span><strong>{label}</strong><small>{t('playsFrom', { site: video.site })}</small></span>
      <a href={src}>{t('openLink')}</a>
    </div>
  );
}

/** The address of a video, pasted on an empty line, becomes the video. */
export function VideoPaste({ onVideo }: { onVideo: (editor: LexicalEditor, src: string) => void }) {
  const [editor] = useLexicalComposerContext();
  useEffect(() => editor.registerCommand(PASTE_COMMAND, (event) => {
    const src = 'clipboardData' in event ? (event.clipboardData?.getData('text/plain').trim() ?? '') : '', selection = $getSelection();
    if (!editor.isEditable() || !webVideo(src) || !$isRangeSelection(selection)) return false;
    if (event.target instanceof Element && event.target.closest('input,textarea,[contenteditable="false"]')) return false;
    const line = selection.anchor.getNode();
    if (!$isParagraphNode(line) || !line.isEmpty() || !$isRootOrShadowRoot(line.getParent())) return false;
    event.preventDefault();
    onVideo(editor, src);
    return true;
  }, COMMAND_PRIORITY_HIGH), [editor, onVideo]);
  return null;
}
