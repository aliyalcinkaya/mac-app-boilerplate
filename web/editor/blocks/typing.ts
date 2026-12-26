import { $isCodeNode, type CodeNode } from '@lexical/code-core';
import { $createListItemNode, $handleListInsertParagraph, $isListItemNode, $isListNode, ListItemNode } from '@lexical/list';
import { CHECK_LIST, registerMarkdownShortcuts, TRANSFORMERS, UNORDERED_LIST, type ElementTransformer, type Transformer } from '@lexical/markdown';
import { $createHorizontalRuleNode, HorizontalRuleNode } from '@lexical/react/LexicalHorizontalRuleNode';
import { $findMatchingParent, mergeRegister } from '@lexical/utils';
import {
  $createNodeSelection, $createParagraphNode, $getSelection, $isDecoratorNode, $isElementNode, $isLineBreakNode, $isNodeSelection, $isParagraphNode, $isRangeSelection, $isRootOrShadowRoot, $isTextNode, $setSelection, COMMAND_PRIORITY_EDITOR,
  COMMAND_PRIORITY_LOW, DELETE_CHARACTER_COMMAND, INDENT_CONTENT_COMMAND, INSERT_PARAGRAPH_COMMAND, KEY_BACKSPACE_COMMAND, KEY_DELETE_COMMAND, KEY_DOWN_COMMAND, KEY_ENTER_COMMAND, KEY_ESCAPE_COMMAND, KEY_TAB_COMMAND,
  OUTDENT_CONTENT_COMMAND, type LexicalEditor, type LexicalNode, type NodeKey, type PointType, type RangeSelection,
} from 'lexical';
import { $startsBlock } from './toggle';

const DEEPEST = 7;
const STEP = '  ';

const $cursor = () => {
  const selection = $getSelection();
  return $isRangeSelection(selection) && selection.isCollapsed() ? selection : null;
};

// Markdown typed as text

const DIVIDER: ElementTransformer = {
  dependencies: [HorizontalRuleNode],
  type: 'element',
  regExp: /^(?:---+|\*\*\*+|___+)\s$/,
  export: () => null,
  replace: (line) => {
    line.insertBefore($createHorizontalRuleNode());
    line.clear();
    line.selectStart();
  },
};

/** `# `, `- `, `1. `, `[] `, `> `, `**bold**` and so on, while they are typed. */
export function registerShortcuts(editor: LexicalEditor) {
  /** The bullet that `- ` has just made. Backspace right after it gives the hyphen back. */
  let fresh: NodeKey | null = null;
  const bullets: ElementTransformer = {
    ...UNORDERED_LIST,
    replace: (line, children, match, isImport) => {
      UNORDERED_LIST.replace(line, children, match, isImport);
      const selection = $getSelection();
      if (match[0] === '- ' && !children.length && $isRangeSelection(selection)) fresh = selection.anchor.key;
    },
  };
  const transformers: Transformer[] = [DIVIDER, CHECK_LIST, ...TRANSFORMERS.map((one) => (one === UNORDERED_LIST ? bullets : one))];
  return mergeRegister(
    registerMarkdownShortcuts(editor, transformers),
    editor.registerUpdateListener(({ editorState }) => {
      if (fresh === null) return;
      const stays = editorState.read(() => {
        const node = $cursor()?.anchor.getNode();
        return $isListItemNode(node) && node.getKey() === fresh && node.isEmpty();
      });
      if (!stays) fresh = null;
    }),
    editor.registerCommand(DELETE_CHARACTER_COMMAND, () => {
      const node = $cursor()?.anchor.getNode(), item = $isListItemNode(node) ? node : node?.getParent(), list = item?.getParent();
      if (editor.isComposing() || !$isListItemNode(item) || !$isListNode(list) || list.getListType() !== 'bullet') return false;
      const givesBack = item.getKey() === fresh;
      // Leaves an empty item where it is, also when the list goes on below.
      if (!$handleListInsertParagraph()) return false;
      fresh = null;
      if (givesBack) $cursor()?.insertText('-');
      return true;
    }, COMMAND_PRIORITY_LOW),
  );
}

// Cursor

function $checkItemAtStart(): ListItemNode | null {
  const cursor = $cursor();
  if (!cursor || cursor.anchor.offset) return null;
  const node = cursor.anchor.getNode(), item = $findMatchingParent(node, $isListItemNode), list = item?.getParent();
  return item && $isListNode(list) && list.getListType() === 'check' && $startsBlock(node, item) ? item : null;
}

/** Deleting towards a table, photo or divider selects it first, so that a second press is needed to lose it. */
function $selectNeighbor(event: KeyboardEvent | null, back: boolean): boolean {
  const cursor = $cursor(), node = cursor?.anchor.getNode(), block = node?.getTopLevelElement();
  if (!cursor || !node || !$isElementNode(block) || $isListNode(block)) return false;
  const neighbor = back ? block.getPreviousSibling() : block.getNextSibling();
  const edge = back ? block.getFirstDescendant() : block.getLastDescendant();
  if (!$isDecoratorNode(neighbor) || !(block.isEmpty() || (node.is(edge) && cursor.anchor.offset === (back ? 0 : node.getTextContentSize())))) return false;
  event?.preventDefault();
  if (block.isEmpty() && $isParagraphNode(block)) block.remove();
  const selection = $createNodeSelection();
  selection.add(neighbor.getKey());
  $setSelection(selection);
  return true;
}

export function registerCursor(editor: LexicalEditor) {
  return mergeRegister(
    editor.registerCommand(KEY_BACKSPACE_COMMAND, (event) => $selectNeighbor(event, true), COMMAND_PRIORITY_LOW),
    editor.registerCommand(KEY_DELETE_COMMAND, (event) => $selectNeighbor(event, false), COMMAND_PRIORITY_LOW),
    // Return before an item adds an empty one above, so that the check stays with its text.
    editor.registerCommand(INSERT_PARAGRAPH_COMMAND, () => {
      const item = $checkItemAtStart();
      if (!item || item.isEmpty()) return false;
      item.insertBefore($createListItemNode(false));
      return true;
    }, COMMAND_PRIORITY_LOW),
    editor.registerCommand(KEY_BACKSPACE_COMMAND, (event) => {
      const above = $checkItemAtStart()?.getPreviousSibling();
      if (!$isListItemNode(above) || !above.isEmpty()) return false;
      event.preventDefault();
      above.remove();
      return true;
    }, COMMAND_PRIORITY_LOW),
    // Return on a selected photo or divider starts a line below it.
    editor.registerCommand(KEY_ENTER_COMMAND, (event) => {
      const selection = $getSelection(), node = $isNodeSelection(selection) ? selection.getNodes().at(-1) : null;
      if (!$isDecoratorNode(node)) return false;
      event?.preventDefault();
      const line = $createParagraphNode();
      node.insertAfter(line);
      line.select();
      return true;
    }, COMMAND_PRIORITY_EDITOR),
  );
}

// Tab

function $codeAround(selection: RangeSelection): CodeNode | null {
  const code = $findMatchingParent(selection.anchor.getNode(), $isCodeNode);
  return code && code.is($findMatchingParent(selection.focus.getNode(), $isCodeNode)) ? code : null;
}

function $indentCode(selection: RangeSelection, code: CodeNode, back: boolean) {
  const children = code.getChildren();
  const childAt = (point: PointType) => {
    const node = point.getNode();
    return node.is(code) ? Math.min(point.offset, Math.max(children.length - 1, 0)) : node.getIndexWithinParent();
  };
  const [first, last] = [childAt(selection.anchor), childAt(selection.focus)].sort((a, b) => a - b) as [number, number];
  const starts = [0, ...children.flatMap((child, at) => ($isLineBreakNode(child) ? [at + 1] : []))];
  const lineOf = (child: number) => starts.findLastIndex((start) => start <= child);
  const from = lineOf(first), to = lineOf(last);
  if (!back && from === to) return selection.insertRawText(STEP);
  for (const start of starts.slice(from, to + 1)) {
    const node = children[start];
    if (!$isTextNode(node)) continue;
    const text = node.getTextContent(), added = back ? -(text.match(/^(?:\t| {1,2})/)?.[0].length ?? 0) : STEP.length;
    if (!added) continue;
    const points = [selection.anchor, selection.focus].filter((point) => point.key === node.getKey()).map((point) => [point, Math.max(0, point.offset + added)] as const);
    // A tab is a node of its own and cannot take other text.
    if (text === '\t') node.remove();
    else {
      node.setTextContent(back ? text.slice(-added) : STEP + text);
      for (const [point, offset] of points) point.set(node.getKey(), offset, 'text');
    }
  }
}

function $isDeepest(selection: RangeSelection) {
  return selection.getNodes().some((node) => {
    const block = $findMatchingParent(node, (one: LexicalNode) => $isListItemNode(one) || $isRootOrShadowRoot(one.getParent()));
    return $isElementNode(block) && block.getIndent() >= DEEPEST;
  });
}

/** Tab indents. After Escape it leaves the editor, so that nobody is caught in it. */
export function registerTab(editor: LexicalEditor) {
  let leaves = false;
  const press = () => void (leaves = false);
  return mergeRegister(
    editor.registerRootListener((root, before) => {
      before?.removeEventListener('pointerdown', press);
      root?.addEventListener('pointerdown', press);
    }),
    editor.registerCommand(KEY_DOWN_COMMAND, (event) => {
      if (!['Tab', 'Shift', 'Escape'].includes(event.key)) leaves = false;
      return false;
    }, COMMAND_PRIORITY_LOW),
    editor.registerCommand(KEY_ESCAPE_COMMAND, (event) => {
      // The / menu takes Escape too, and may be asked after this.
      queueMicrotask(() => {
        if (!event.defaultPrevented) leaves = true;
      });
      return false;
    }, COMMAND_PRIORITY_LOW),
    editor.registerCommand(KEY_TAB_COMMAND, (event) => {
      const selection = $getSelection();
      if (!editor.isEditable() || leaves || event.isComposing || event.altKey || event.ctrlKey || event.metaKey || !$isRangeSelection(selection)) {
        leaves = false;
        return false;
      }
      event.preventDefault();
      const code = $codeAround(selection);
      if (code) $indentCode(selection, code, event.shiftKey);
      else if (event.shiftKey) editor.dispatchCommand(OUTDENT_CONTENT_COMMAND, undefined);
      else if (!$isDeepest(selection)) editor.dispatchCommand(INDENT_CONTENT_COMMAND, undefined);
      return true;
    }, COMMAND_PRIORITY_EDITOR),
  );
}
