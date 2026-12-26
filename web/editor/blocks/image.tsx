import { $isListItemNode, $isListNode, type ListItemNode } from '@lexical/list';
import { useLexicalComposerContext } from '@lexical/react/LexicalComposerContext';
import { useLexicalEditable } from '@lexical/react/useLexicalEditable';
import { useLexicalNodeSelection } from '@lexical/react/useLexicalNodeSelection';
import { $isHeadingNode, DRAG_DROP_PASTE } from '@lexical/rich-text';
import { $findMatchingParent, mergeRegister } from '@lexical/utils';
import {
  $createParagraphNode, $getNodeByKey, $getRoot, $getSelection, $insertNodes, $isRangeSelection, CLICK_COMMAND, COMMAND_PRIORITY_LOW, DecoratorNode, HISTORY_PUSH_TAG, KEY_BACKSPACE_COMMAND, KEY_DELETE_COMMAND,
  type DOMConversionMap, type LexicalEditor, type LexicalNode, type NodeKey, type SerializedLexicalNode,
} from 'lexical';
import { ImageOff, X } from 'lucide-react';
import { useEffect, useRef, useState, type ReactNode } from 'react';
import { isLink, isShown, mediaOf, webVideo } from '../addresses';
import { mediaHtml } from '../markdown/html';
import { notify } from '../notice';
import { mediaIn, photos } from '../photos';
import type { Photo } from '../protocol';
import { t } from '../texts';
import { Player, VideoPaste, WebVideoCard } from './media';
import { $isToggleNode } from './toggle';

type SavedImage = SerializedLexicalNode & { src: string; alt: string; title?: string };

/** A photo, film or sound, or a video of a web site: what it is follows from its address. */
export class ImageNode extends DecoratorNode<ReactNode> {
  __src: string;
  __alt: string;
  __title: string;

  static getType() {
    return 'image';
  }
  static clone(node: ImageNode) {
    return new ImageNode(node.__src, node.__alt, node.__title, node.__key);
  }
  static importJSON(saved: SavedImage) {
    return new ImageNode(saved.src, saved.alt, saved.title).updateFromJSON(saved);
  }
  static importDOM(): DOMConversionMap | null {
    const media = (element: HTMLElement) => {
      const src = (element.getAttribute('src') ?? element.querySelector('source')?.getAttribute('src'))?.trim() ?? '', isFrame = element.tagName === 'IFRAME';
      if (isFrame ? !webVideo(src) : !isShown(src) && !isLink(src)) return null;
      const alt = element.getAttribute(isFrame ? 'title' : 'alt') ?? element.getAttribute('aria-label') ?? '';
      return { conversion: () => ({ node: new ImageNode(src, alt), forChild: () => null }), priority: 0 as const };
    };
    return { img: media, video: media, audio: media, iframe: media };
  }
  constructor(src: string, alt = '', title = '', key?: NodeKey) {
    super(key);
    this.__src = src;
    this.__alt = alt;
    this.__title = title;
  }
  exportJSON(): SavedImage {
    return { ...super.exportJSON(), src: this.__src, alt: this.__alt, ...(this.__title ? { title: this.__title } : {}) };
  }
  exportDOM() {
    const holder = document.createElement('div');
    holder.innerHTML = mediaHtml(this.__src, this.__alt);
    return { element: (holder.firstElementChild ?? document.createElement('span')) as HTMLElement };
  }
  getTextContent() {
    return this.__alt;
  }
  createDOM() {
    const element = document.createElement('div');
    element.className = 'image';
    return element;
  }
  updateDOM(): false {
    return false;
  }
  isInline(): false {
    return false;
  }
  decorate() {
    return <Picture src={this.__src} alt={this.__alt} title={this.__title} nodeKey={this.__key} />;
  }
}

function Picture({ src, alt, title, nodeKey }: { src: string; alt: string; title: string; nodeKey: NodeKey }) {
  const [editor] = useLexicalComposerContext();
  const editable = useLexicalEditable();
  const [isSelected, select, clear] = useLexicalNodeSelection(nodeKey);
  const [isMissing, setMissing] = useState(false);
  const remove = () =>
    editor.update(() => {
      const next = $createParagraphNode();
      $getNodeByKey(nodeKey)?.replace(next);
      next.selectEnd();
    }, { tag: HISTORY_PUSH_TAG });
  useEffect(() => {
    if (!isSelected) return;
    const drop = (event: KeyboardEvent) => {
      event.preventDefault();
      remove();
      return true;
    };
    return mergeRegister(editor.registerCommand(KEY_BACKSPACE_COMMAND, drop, COMMAND_PRIORITY_LOW), editor.registerCommand(KEY_DELETE_COMMAND, drop, COMMAND_PRIORITY_LOW));
  }, [editor, isSelected]);
  const figure = useRef<HTMLElement>(null);
  // As a command, because the editor would otherwise clear the selection again.
  useEffect(() => editor.registerCommand(CLICK_COMMAND, (event) => {
    if (!editable || !(event.target instanceof Element) || !figure.current?.contains(event.target) || event.target.closest('a,button')) return false;
    clear();
    select(true);
    return true;
  }, COMMAND_PRIORITY_LOW), [editor, editable, clear, select]);
  const kind = mediaOf(src), video = webVideo(src), isOutside = !video && !isShown(src);
  const [isOutsideText, isMissingText, removeText] = ({ photo: ['photoOutside', 'photoMissing', 'removePhoto'], video: ['videoOutside', 'videoMissing', 'removeVideo'], sound: ['soundOutside', 'soundMissing', 'removeSound'] } as const)[video ? 'video' : kind];
  return (
    <figure ref={figure} data-selected={isSelected || undefined} data-kind={video ? 'video' : kind}>
      {video ? <WebVideoCard src={src} name={alt} video={video} /> : isOutside || isMissing ? (
        <div className="photo-card">
          <ImageOff aria-hidden />
          <span><strong>{alt || src}</strong><small>{t(isOutside ? isOutsideText : isMissingText)}</small></span>
          {isLink(src) && <a href={src}>{t('openLink')}</a>}
        </div>
      ) : kind === 'photo' ? <img src={src} alt={alt} title={title || undefined} draggable={false} onError={() => setMissing(true)} />
        : <Player src={src} name={alt} title={title || undefined} isSound={kind === 'sound'} onError={() => setMissing(true)} />}
      {editable && <button type="button" className="icon" title={t(removeText)} aria-label={t(removeText)} onClick={remove}><X /></button>}
    </figure>
  );
}

/** Above or below one block, so that no text is split. */
type Place = { key: NodeKey; below: boolean };
type Marker = Place & { top: number; left: number; width: number };
/** What a photo can go above and below, and the blocks that say how high that is. */
type Row = { above: NodeKey; below: NodeKey; first: NodeKey; last: NodeKey };

function $rowsIn(blocks: LexicalNode[]): Row[] {
  const row = (block: LexicalNode): Row => ({ above: block.getKey(), below: block.getKey(), first: block.getKey(), last: block.getKey() });
  return blocks.flatMap((block) => {
    if ($isToggleNode(block) && block.isOpen()) {
      const [title, ...body] = block.getChildren();
      return [{ ...row(title!), above: block.getKey() }, ...$rowsIn(body)];
    }
    if (!$isListNode(block)) return [row(block)];
    // An item and the list under it stay together.
    return block.getChildren<ListItemNode>().filter((item) => !$isListNode(item.getFirstChild())).map((item) => {
      const next = item.getNextSibling(), last = $isListItemNode(next) && $isListNode(next.getFirstChild()) ? next : item;
      return { ...row(item), below: last.getKey(), last: last.getKey() };
    });
  });
}

function placeAt(editor: LexicalEditor, y: number): Marker | undefined {
  let marker: Marker | undefined;
  for (const { above, below, first, last } of editor.read(() => $rowsIn($getRoot().getChildren()))) {
    const box = editor.getElementByKey(first)?.getBoundingClientRect(), bottom = editor.getElementByKey(last)?.getBoundingClientRect().bottom;
    if (!box || bottom === undefined) continue;
    const { top, left, width } = box;
    if (y < (top + bottom) / 2) return marker ?? { key: above, below: false, top: top - 2, left, width };
    marker = { key: below, below: true, top: bottom + 1, left, width };
  }
  return marker;
}

export function insertPhotos(editor: LexicalEditor, added: Photo[], place?: Place) {
  if (!added.length) return;
  editor.update(() => {
    const after = $createParagraphNode();
    const blocks = [...added.map(({ src, alt }) => new ImageNode(src, alt)), after];
    const target = (place && $getNodeByKey(place.key)) || $headingAtCursor();
    if (target && place?.below) blocks.reduce<LexicalNode>((last, block) => last.insertAfter(block), target);
    else if (target) {
      const block = $isListItemNode(target) ? target.getParentOrThrow() : target;
      for (const photo of blocks) block.insertBefore(photo);
    } else {
      if (!$getSelection()) $getRoot().selectEnd();
      $insertNodes(blocks);
    }
    after.selectEnd();
  }, { tag: HISTORY_PUSH_TAG });
}

/** $insertNodes fails at the start of a heading: it replaces the heading and then looks for the parent of the old one. */
function $headingAtCursor() {
  const selection = $getSelection();
  if (!$isRangeSelection(selection) || !selection.isCollapsed() || selection.anchor.offset) return null;
  const node = selection.anchor.getNode(), heading = $findMatchingParent(node, $isHeadingNode);
  return heading && !heading.isEmpty() && (node.is(heading) || node.is(heading.getFirstDescendant())) ? heading : null;
}

export async function choosePhotos(editor: LexicalEditor, kind: 'photo' | 'video' = 'photo') {
  if (photos.canSave && editor.isEditable()) insertPhotos(editor, await photos.pick(kind));
}
const insertVideo = (editor: LexicalEditor, src: string) => insertPhotos(editor, [{ src }]);

/** Photos, films and sounds pasted into the text or dropped anywhere on the page. */
export function PhotoDrops() {
  const [editor] = useLexicalComposerContext();
  const [marker, setMarker] = useState<Marker>();
  useEffect(() => {
    const add = (files: File[], from: 'drop' | 'paste', place?: Place) => {
      if (!files.length || !photos.canSave) return notify(t('onlyPhotos'));
      void photos.save(files, from).then((saved) => insertPhotos(editor, saved, place));
    };
    const drag = (event: DragEvent) => {
      if (!event.dataTransfer?.types.includes('Files') || (event.target as Element).closest?.('[data-photo-target]')) return setMarker(undefined);
      // Never let the page open or paste a file by itself.
      event.preventDefault();
      event.stopPropagation();
      const place = editor.isEditable() && photos.canSave && !(event.target as Element).closest?.('.panel') ? placeAt(editor, event.clientY) : undefined;
      event.dataTransfer.dropEffect = place ? 'copy' : 'none';
      setMarker(event.type === 'dragover' ? place : undefined);
      if (event.type === 'drop' && place) add(mediaIn(event.dataTransfer?.files), 'drop', place);
    };
    const leave = (event: DragEvent) => {
      if (!event.relatedTarget) setMarker(undefined);
    };
    const stop = new AbortController(), options = { capture: true, signal: stop.signal };
    window.addEventListener('dragover', drag, options);
    window.addEventListener('drop', drag, options);
    window.addEventListener('dragleave', leave, options);
    return mergeRegister(
      () => stop.abort(),
      editor.registerCommand(DRAG_DROP_PASTE, (files) => {
        add(mediaIn(files), 'paste');
        return true;
      }, COMMAND_PRIORITY_LOW),
    );
  }, [editor]);
  return <>{marker && <div className="drop-line" style={{ top: marker.top, left: marker.left, width: marker.width }} />}<VideoPaste onVideo={insertVideo} /></>;
}
