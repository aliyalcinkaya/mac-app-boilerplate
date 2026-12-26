import { $isListItemNode, $isListNode } from '@lexical/list';
import { $findMatchingParent } from '@lexical/utils';
import { $addUpdateTag, $getSelection, $isRootOrShadowRoot, HISTORY_PUSH_TAG, type LexicalEditor, type LexicalNode } from 'lexical';

// ⌃⌘↑ and ⌃⌘↓ move the lines of the selection, as in Notes.

/** Lexical keeps an inner list in an item of its own, below the item it belongs to. */
const $isInnerList = (node: LexicalNode | null | undefined) => $isListItemNode(node) && $isListNode(node.getFirstChild());
const $isWhole = (node: LexicalNode) => $isRootOrShadowRoot(node.getParent());
const $blockOf = (node: LexicalNode) => ($isWhole(node) ? node : $findMatchingParent(node, $isWhole));

/** The first and the last line of the selection, side by side in the same list or on the same level of the page. */
function $lines(): [LexicalNode, LexicalNode] | null {
  const nodes = $getSelection()?.getNodes() ?? [];
  if (!nodes.length) return null;
  const items = nodes.map((node) => $findMatchingParent(node, (one) => $isListItemNode(one) && !$isInnerList(one)));
  const isInOneList = items.every((item) => item?.getParent()?.is(items[0]?.getParent()));
  const lines = isInOneList ? items : nodes.map($blockOf);
  const [first, last] = [lines[0], lines.at(-1)];
  if (!first || !last || !first.getParent()?.is(last.getParent())) return null;
  return first.isBefore(last) || first.is(last) ? [first, last] : [last, first];
}

export function moveLines(editor: LexicalEditor, up: boolean) {
  if (!editor.isEditable()) return;
  editor.update(() => {
    const lines = $lines();
    if (!lines) return;
    let [first, last] = lines;
    if ($isInnerList(last.getNextSibling())) last = last.getNextSibling()!;
    // What stands in the way goes to the other side, so that the cursor and the selection stay where they are.
    const next = up ? first.getPreviousSibling() : last.getNextSibling();
    if (!next) return;
    const other = up ? ($isInnerList(next) ? next.getPreviousSibling() : null) : $isInnerList(next.getNextSibling()) ? next.getNextSibling() : null;
    $addUpdateTag(HISTORY_PUSH_TAG);
    if (up) {
      last.insertAfter(next);
      if (other) last.insertAfter(other);
    } else {
      first.insertBefore(next);
      if (other) first.insertBefore(other);
    }
  });
}
