import { $isListNode, type ListItemNode } from '@lexical/list';
import { mergeRegister } from '@lexical/utils';
import {
  $createParagraphNode, $getNearestNodeFromDOMNode, $getNodeByKey, $getRoot, $getSelection, $hasUpdateTag, $isDecoratorNode, $isElementNode, $isParagraphNode, $isRangeSelection, COMMAND_PRIORITY_HIGH, ElementNode, HISTORY_PUSH_TAG,
  KEY_BACKSPACE_COMMAND, KEY_ENTER_COMMAND, type DOMConversionMap, type ElementDOMSlot, type LexicalEditor, type LexicalNode, type NodeKey, type ParagraphNode, type SerializedElementNode,
} from 'lexical';
import { LOADED } from '../history';
import { t } from '../texts';

const CHEVRON = 'm9 6 6 6-6 6';
const CROSS = 'M18 6 6 18M6 6l12 12';

/** A section that opens and closes. Its first block is the title; the others are ordinary blocks. */
export class ToggleNode extends ElementNode {
  __open: boolean;

  static getType() {
    return 'toggle';
  }
  static clone(node: ToggleNode) {
    return new ToggleNode(node.__open, node.__key);
  }
  static importJSON(saved: SerializedElementNode & { open: boolean }) {
    return new ToggleNode(saved.open !== false).updateFromJSON(saved);
  }
  /** Sections on web pages. */
  static importDOM(): DOMConversionMap {
    return {
      details: () => ({ conversion: (element) => ({ node: new ToggleNode(element.hasAttribute('open')), after: $inBlocks }), priority: 1 }),
      summary: () => ({ conversion: () => ({ node: $createParagraphNode() }), priority: 1 }),
    };
  }
  constructor(open = true, key?: NodeKey) {
    super(key);
    this.__open = open;
  }
  exportJSON() {
    return { ...super.exportJSON(), open: this.isOpen() };
  }
  createDOM() {
    const element = document.createElement('div');
    element.className = 'toggle';
    element.append(button('toggle-open', CHEVRON), button('toggle-remove', CROSS));
    element.lastElementChild!.setAttribute('aria-label', t('removeSection'));
    element.lastElementChild!.setAttribute('title', t('removeSection'));
    showOpen(element, this.__open);
    return element;
  }
  getDOMSlot(element: HTMLElement): ElementDOMSlot<HTMLElement> {
    return super.getDOMSlot(element).withAfter(element.querySelector(':scope > .toggle-open')).withBefore(element.querySelector(':scope > .toggle-remove'));
  }
  exportDOM() {
    return { element: document.createElement('div') };
  }
  updateDOM(before: ToggleNode, element: HTMLElement) {
    if (before.__open !== this.__open) showOpen(element, this.__open);
    return false;
  }
  isShadowRoot() {
    return true;
  }
  canBeEmpty(): false {
    return false;
  }
  isOpen() {
    return this.getLatest().__open;
  }
  setOpen(open: boolean) {
    this.getWritable().__open = open;
    return this;
  }
}

/** Loose text goes into lines of its own, and there is always a title and a line below it. */
function $inBlocks(children: LexicalNode[]): LexicalNode[] {
  const blocks: LexicalNode[] = [];
  let line: ParagraphNode | null = null;
  for (const child of children) {
    if (($isElementNode(child) || $isDecoratorNode(child)) && !child.isInline()) {
      line = null;
      blocks.push(child);
    } else {
      if (!line) blocks.push((line = $createParagraphNode()));
      line.append(child);
    }
  }
  if (!$isParagraphNode(blocks[0])) blocks.unshift($createParagraphNode());
  if (blocks.length < 2) blocks.push($createParagraphNode());
  return blocks;
}

function button(name: string, path: string) {
  const element = document.createElement('button');
  element.type = 'button';
  element.contentEditable = 'false';
  element.className = name;
  element.innerHTML = `<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="${path}"/></svg>`;
  return element;
}

/** Only on screen, which is all that a reader or a search needs. */
export function showOpen(element: Element, open: boolean) {
  element.toggleAttribute('data-open', open);
  const control = element.querySelector(':scope > .toggle-open');
  control?.setAttribute('aria-expanded', String(open));
  control?.setAttribute('aria-label', t(open ? 'closeSection' : 'openSection'));
}

export const $isToggleNode = (node: LexicalNode | null | undefined): node is ToggleNode => node instanceof ToggleNode;

/** The toggle whose title holds this node. */
function $titledBy(node: LexicalNode): ToggleNode | null {
  const block = node.getTopLevelElement(), toggle = block?.getParent();
  return $isToggleNode(toggle) && block?.is(toggle.getFirstChild()) && !$isListNode(block) ? toggle : null;
}

/** A title is a line of writing, because Markdown and HTML can hold nothing else there. The first item of a list becomes it, and a table or a photo goes below. */
function $keepTitle(toggle: ToggleNode) {
  const first = toggle.getFirstChild();
  // A saved note looks as it did.
  if ($hasUpdateTag(LOADED) || !($isListNode(first) || $isDecoratorNode(first) || $isToggleNode(first))) return;
  const title = $createParagraphNode(), item = $isListNode(first) ? first.getFirstChild<ListItemNode>() : null;
  first.insertBefore(title);
  if (!item || $isListNode(item.getFirstChild())) return;
  const selection = $getSelection();
  title.append(...item.getChildren());
  if ($isRangeSelection(selection)) {
    for (const point of [selection.anchor, selection.focus]) if (point.key === item.getKey()) point.set(title.getKey(), point.offset, 'element');
  }
  item.remove();
}

/** A line of plain writing becomes the title. */
export function $insertToggle() {
  const selection = $getSelection() ?? $getRoot().selectEnd();
  if (!$isRangeSelection(selection)) return;
  const block = selection.anchor.getNode().getTopLevelElement(), around = block ? $titledBy(block) : null;
  const toggle = new ToggleNode(), line = $isParagraphNode(block) && !around ? block : null;
  const title = line ?? $createParagraphNode(), body = $createParagraphNode();
  if (line) line.insertBefore(toggle);
  else if (around ?? block) (around ?? block)!.insertAfter(toggle);
  else $getRoot().append(toggle);
  toggle.append(title, body);
  if (!toggle.getNextSibling()) toggle.insertAfter($createParagraphNode());
  (title.isEmpty() ? title : body).selectEnd();
}

export function setToggleOpen(editor: LexicalEditor, key: NodeKey, open: boolean) {
  editor.update(() => {
    const toggle = $getNodeByKey(key), selection = $getSelection();
    if (!$isToggleNode(toggle)) return;
    toggle.setOpen(open);
    const title = toggle.getFirstChild();
    if (open || !$isElementNode(title) || !$isRangeSelection(selection)) return;
    // A cursor left in hidden text would type where nobody sees it.
    const isHidden = [selection.anchor, selection.focus].some((point) => {
      const node = point.getNode();
      return toggle.isParentOf(node) && !title.is(node) && !title.isParentOf(node);
    });
    if (isHidden) title.selectEnd();
  });
}

function $removeToggle(toggle: ToggleNode) {
  const next = toggle.getNextSibling() ?? toggle.getPreviousSibling();
  toggle.remove();
  if ($isElementNode(next)) next.selectStart();
  else if ($getRoot().isEmpty()) {
    const paragraph = $createParagraphNode();
    $getRoot().append(paragraph);
    paragraph.select();
  }
}

function $onEnter(event: KeyboardEvent | null): boolean {
  const selection = $getSelection();
  if (!$isRangeSelection(selection) || !selection.isCollapsed() || event?.shiftKey) return false;
  const node = selection.anchor.getNode(), titled = $titledBy(node);
  if (titled) {
    event?.preventDefault();
    titled.setOpen(true);
    const title = titled.getFirstChildOrThrow(), next = title.getNextSibling();
    if ($isParagraphNode(next) && next.isEmpty()) next.selectStart();
    else {
      const body = $createParagraphNode();
      title.insertAfter(body);
      body.selectStart();
    }
    return true;
  }
  // Return on an empty last line leaves the toggle, as it leaves a list.
  const toggle = node.getParent();
  if (!$isToggleNode(toggle) || !$isParagraphNode(node) || !node.isEmpty() || !node.is(toggle.getLastChild()) || toggle.getChildrenSize() < 3) return false;
  event?.preventDefault();
  toggle.insertAfter(node);
  node.selectStart();
  return true;
}

/** Whether offset 0 of `node` is the very start of `block`. */
export function $startsBlock(node: LexicalNode, block: LexicalNode) {
  for (let at: LexicalNode | null = node; at && !at.is(block); at = at.getParent()) if (at.getPreviousSibling()) return false;
  return true;
}

/** At the start of the title, the toggle becomes plain blocks. On the line below a toggle, the cursor goes in, so that no text is joined to one that is hidden. */
function $onBackspace(event: KeyboardEvent | null): boolean {
  const selection = $getSelection();
  if (!$isRangeSelection(selection) || !selection.isCollapsed() || selection.anchor.offset) return false;
  const node = selection.anchor.getNode(), block = node.getTopLevelElement();
  if (!block || !$startsBlock(node, block)) return false;
  const before = block.getPreviousSibling();
  if ($isToggleNode(before) && $isParagraphNode(block)) {
    event?.preventDefault();
    const end = before.isOpen() ? before.getLastChild() : before.getFirstChild();
    if (block.isEmpty() && block.getNextSibling()) block.remove();
    if ($isElementNode(end)) end.selectEnd();
    else before.getFirstChildOrThrow<ElementNode>().selectEnd();
    return true;
  }
  const toggle = $titledBy(node), title = toggle?.getFirstChild();
  if (!toggle || !$isElementNode(title)) return false;
  event?.preventDefault();
  for (const child of toggle.getChildren()) toggle.insertBefore(child);
  toggle.remove();
  title.selectStart();
  return true;
}

export function registerToggle(editor: LexicalEditor) {
  const buttonOf = (event: Event) => (event.target as Element).closest?.('.toggle > .toggle-open, .toggle > .toggle-remove') ?? null;
  const press = (event: MouseEvent) => {
    // A press on a button leaves the cursor alone.
    if (buttonOf(event)) event.preventDefault();
  };
  const click = (event: MouseEvent) => {
    const control = buttonOf(event), element = control?.parentElement;
    if (!control || !element) return;
    event.preventDefault();
    const removes = control.classList.contains('toggle-remove');
    if (!editor.isEditable()) {
      if (!removes) showOpen(element, !element.hasAttribute('data-open'));
      return;
    }
    const key = editor.read(() => $getNearestNodeFromDOMNode(element)?.getKey());
    if (!key) return;
    // What is on screen counts: a search may have opened it.
    if (!removes) return setToggleOpen(editor, key, !element.hasAttribute('data-open'));
    editor.update(() => {
      const toggle = $getNodeByKey(key);
      if ($isToggleNode(toggle)) $removeToggle(toggle);
    }, { tag: HISTORY_PUSH_TAG });
  };
  return mergeRegister(
    editor.registerNodeTransform(ToggleNode, $keepTitle),
    editor.registerRootListener((root, before) => {
      before?.removeEventListener('mousedown', press);
      before?.removeEventListener('click', click);
      root?.addEventListener('mousedown', press);
      root?.addEventListener('click', click);
    }),
    editor.registerCommand(KEY_ENTER_COMMAND, $onEnter, COMMAND_PRIORITY_HIGH),
    editor.registerCommand(KEY_BACKSPACE_COMMAND, $onBackspace, COMMAND_PRIORITY_HIGH),
  );
}
