import { $isCodeNode } from '@lexical/code-core';
import { $isLinkNode } from '@lexical/link';
import { $createQuoteNode } from '@lexical/rich-text';
import { $dfs, $findMatchingParent, $insertNodeToNearestRoot, mergeRegister } from '@lexical/utils';
import {
  $copyNode, $createLineBreakNode, $createParagraphNode, $createTextNode, $getRoot, $getSelection, $hasUpdateTag, $insertNodes, $isElementNode, $isLineBreakNode, $isParagraphNode, $isRangeSelection, $isRootOrShadowRoot,
  $parseSerializedNode, COMMAND_PRIORITY_NORMAL, PASTE_COMMAND, type DOMConversionMap, type ElementNode, type LexicalEditor, type LexicalNode, type SerializedLexicalNode,
} from 'lexical';
import { LOADED } from '../history';
import { readMarkdown } from '../markdown/blocks';
import { tableAt, writeTable } from '../markdown/table';
import { isRefused, tableInTabs, tablesInHtml } from '../table/clipboard';
import { $createTableNode, TableNode } from '../table/node';
import { ImageNode } from './image';

/** Pasted HTML can put a table or a picture inside a line of text. Only the top of a page or a section can hold them. */
function $lift(node: TableNode | ImageNode) {
  // A saved note looks as it did.
  if ($isRootOrShadowRoot(node.getParent()) || $hasUpdateTag(LOADED)) return;
  $leaveLink(node);
  const parent = node.getParentOrThrow(), block = node.getTopLevelElementOrThrow();
  let last: LexicalNode = node;
  if ($isParagraphNode(block) && block.is(parent)) {
    const after = node.getNextSiblings(), before = node.getPreviousSiblings();
    if (after.length) parent.insertAfter($createParagraphNode().append(...after));
    parent.insertAfter(node);
    if (!before.length) parent.remove();
  } else {
    // Below the whole list, heading or quote, in the order they stood in.
    last = block;
    for (const { node: one } of $dfs(block)) {
      if (!(one instanceof TableNode || one instanceof ImageNode)) continue;
      $leaveLink(one);
      const holder = one.getParentOrThrow();
      $closeGap(one);
      last = last.insertAfter(one);
      $removeEmpty(holder);
    }
  }
  const selection = $getSelection();
  // A cursor behind the picture would now stand between two blocks, where nobody can type.
  if ($isRangeSelection(selection) && $isRootOrShadowRoot(selection.anchor.getNode())) $selectBelow(last);
  else if (!last.getNextSibling()) last.insertAfter($createParagraphNode());
}

/** What follows in the link becomes a link of its own. */
function $leaveLink(node: LexicalNode) {
  const link = node.getParent();
  if (!$isLinkNode(link)) return;
  const after = node.getNextSiblings();
  if (after.length) link.insertAfter($copyNode(link).append(...after));
  link.insertAfter(node);
  if (link.isEmpty()) link.remove();
}

/** Words around a picture that goes do not run into each other, and it leaves no empty line. */
function $closeGap(node: LexicalNode) {
  const before = node.getPreviousSibling(), after = node.getNextSibling();
  if ($isLineBreakNode(before) && (!after || $isLineBreakNode(after))) before.remove();
  else if ($isLineBreakNode(after) && !before) after.remove();
  else if (before?.isInline() && after?.isInline() && !/\s$/.test(before.getTextContent()) && !/^\s/.test(after.getTextContent())) node.insertBefore($createTextNode(' '));
}

function $removeEmpty(node: ElementNode) {
  for (const one of [node, ...node.getParents()]) {
    // A list goes by itself with its last item.
    if (!one.isAttached()) continue;
    if (!one.isEmpty() || $isRootOrShadowRoot(one)) return;
    one.remove();
  }
}

/** A quote holds one text here, so the paragraphs and lists in one on a web page become its lines. */
function $inLines(children: LexicalNode[]): LexicalNode[] {
  const out: LexicalNode[] = [];
  let isNext = false;
  const add = (node: LexicalNode) => {
    if ($isElementNode(node) && !node.isInline()) {
      isNext = true;
      node.getChildren().forEach(add);
      isNext = true;
      return;
    }
    if (isNext && out.length && !$isLineBreakNode(out.at(-1))) out.push($createLineBreakNode());
    isNext = false;
    out.push(node);
  };
  children.forEach(add);
  return out;
}
export const quotesOnPages: DOMConversionMap = { blockquote: () => ({ conversion: () => ({ node: $createQuoteNode(), after: $inLines }), priority: 1 }) };

function $selectBelow(node: LexicalNode) {
  if ($isElementNode(node)) return void node.selectEnd();
  const next = node.getNextSibling() ?? node.insertAfter($createParagraphNode());
  if ($isElementNode(next)) next.selectStart();
  else next?.selectPrevious();
}

function $insertBlocks(nodes: LexicalNode[]) {
  const last = nodes.at(-1);
  if (!last) return;
  const selection = $getSelection() ?? $getRoot().selectEnd();
  if (!$isRangeSelection(selection)) return $insertNodes(nodes);
  if (!selection.isCollapsed()) selection.removeText();
  const block = selection.anchor.getNode().getTopLevelElement();
  if ($isParagraphNode(block) && block.isEmpty() && $isRootOrShadowRoot(block.getParent())) {
    for (const node of nodes) block.insertBefore(node);
    block.remove();
  } else if (nodes.length === 1 && !$isElementNode(last)) $insertNodeToNearestRoot(last);
  else $insertNodes(nodes);
  $selectBelow(last);
}

const holdsTable = (lines: string[]) => lines.some((line, at) => line.includes('|') && tableAt(lines, at, true));

function $paste(event: ClipboardEvent): boolean {
  const data = event.clipboardData, selection = $getSelection();
  if (!data) return false;
  const plain = data.getData('text/plain').replace(/\r\n?/g, '\n');
  if ($isRangeSelection(selection) && $findMatchingParent(selection.anchor.getNode(), $isCodeNode)) {
    if (!plain) return false;
    event.preventDefault();
    selection.insertRawText(plain);
    return true;
  }
  const html = data.getData('text/html');
  if (data.getData('application/x-lexical-editor')) return false;
  if (tablesInHtml(html).some(isRefused)) {
    event.preventDefault();
    return true;
  }
  if (data.files.length || !plain || /<table\b/i.test(html)) return false;
  if (holdsTable(plain.split('\n'))) {
    event.preventDefault();
    const markdown = tidied(plain);
    if (markdown !== null) $insertBlocks(readMarkdown(markdown).root.children.map((node) => $parseSerializedNode(node as SerializedLexicalNode)));
    return true;
  }
  const table = html ? null : tableInTabs(plain);
  if (!table) return false;
  event.preventDefault();
  if (!isRefused(table)) $insertBlocks([$createTableNode(table)]);
  return true;
}

/** Pasted tables may have short dividing lines and rows longer than the heading. They are written out in full first. Null when one is too large. */
export function tidied(text: string): string | null {
  const lines = text.split('\n'), out: string[] = [];
  let isCode = false;
  for (let at = 0; at < lines.length; at++) {
    const line = lines[at]!;
    if (/^\s*(?:```|~~~)/.test(line)) isCode = !isCode;
    const table = isCode || !line.includes('|') ? null : tableAt(lines, at, true);
    if (table && isRefused(table.data)) return null;
    out.push(table ? writeTable(table.data, table.align) : line);
    if (table) at = table.end - 1;
  }
  return out.join('\n');
}

export function registerPaste(editor: LexicalEditor) {
  return mergeRegister(
    editor.registerNodeTransform(TableNode, $lift),
    editor.registerNodeTransform(ImageNode, $lift),
    editor.registerCommand(PASTE_COMMAND, (event) => {
      if (!editor.isEditable() || !('clipboardData' in event)) return false;
      if (event.target instanceof Element && event.target.closest('input,textarea,[contenteditable="false"]')) return false;
      return $paste(event);
    }, COMMAND_PRIORITY_NORMAL),
  );
}
