// The document as it is saved: Lexical's own JSON, written out so that Markdown can be read and written without an editor.

export type Saved = { type: string; version?: number; $?: { markdown?: Origin; [key: string]: unknown } };
export type SavedText = Saved & { type: 'text' | 'tab' | 'code-highlight'; text: string; format: number; style?: string; detail?: number; mode?: string };
export type SavedBreak = Saved & { type: 'linebreak' };
export type SavedLink = Saved & { type: 'link' | 'autolink'; url: string; title?: string | null; children: SavedInline[]; isUnlinked?: boolean };
export type SavedInline = SavedText | SavedBreak | SavedLink;
export type SavedElement = Saved & { children: Saved[] };
export type SavedItem = SavedElement & { type: 'listitem'; value: number; checked?: boolean };
export type SavedList = Saved & { type: 'list'; listType: 'bullet' | 'number' | 'check'; start: number; tag: 'ul' | 'ol'; children: SavedItem[] };
export type SavedTable = Saved & { type: 'table'; headers: string[]; rows: string[][] };
export type SavedDocument = { format: 1; root: SavedElement };

/** What a block looked like in the Markdown it came from. Kept so that a block nobody changed is written back letter for letter. */
export type Origin = {
  /** The original text, when this app would spell it differently. */
  text?: string;
  /** `mark` of this app's spelling. When it no longer fits, the block was changed. */
  now?: string;
  /** What stood between the block before and this one, when it was not one blank line. */
  gap?: string;
  /** What stood after the last block. */
  tail?: string;
  /** Line breaks that are only spaces in other apps: without a backslash or two spaces before them. */
  soft?: true;
  /** A code block that is not one: Markdown the editor has no block for, shown and saved as it is. */
  raw?: true;
};

export type Link = { url: string; title?: string };
export type Marks = { bold?: true; italic?: true; underline?: true; strike?: true; highlight?: true; code?: true; link?: Link };
/** Text of one formatting, or a line break (`\n` on its own, never formatted). */
export type Piece = { text: string; marks: Marks };

const BOLD = 1, ITALIC = 2, STRIKE = 4, UNDERLINE = 8, CODE = 16, HIGHLIGHT = 128;
const element = { direction: null, format: '', indent: 0, version: 1 } as const;

/** Neighbours always differ in formatting, and none is empty. */
export function joined(pieces: Piece[]): Piece[] {
  const out: Piece[] = [];
  for (const piece of pieces) {
    for (const [at, text] of piece.text.split('\n').entries()) {
      if (at > 0) out.push({ text: '\n', marks: {} });
      if (!text) continue;
      const last = out.at(-1);
      if (last && last.text !== '\n' && sameMarks(last.marks, piece.marks)) out[out.length - 1] = { text: last.text + text, marks: last.marks };
      else out.push({ text, marks: piece.marks });
    }
  }
  return out;
}

export const sameLink = (a?: Link, b?: Link) => a?.url === b?.url && (a?.title ?? '') === (b?.title ?? '');
export const sameMarks = (a: Marks, b: Marks) =>
  !a.bold === !b.bold && !a.italic === !b.italic && !a.underline === !b.underline && !a.strike === !b.strike && !a.highlight === !b.highlight && !a.code === !b.code && sameLink(a.link, b.link);
export const samePieces = (a: Piece[], b: Piece[]) => a.length === b.length && a.every((piece, at) => piece.text === b[at]!.text && sameMarks(piece.marks, b[at]!.marks));
export const textOf = (pieces: Piece[]) => pieces.map((piece) => piece.text).join('');

/** The writing in a block. What Markdown has no sign for, such as a text size, stays only in the document. */
export function piecesOf(children: readonly Saved[], link?: Link): Piece[] {
  const out: Piece[] = [];
  for (const child of children) {
    if (child.type === 'linebreak') out.push({ text: '\n', marks: {} });
    else if ('text' in child) {
      const { text, format } = child as SavedText;
      const marks: Marks = {};
      if (format & BOLD) marks.bold = true;
      if (format & ITALIC) marks.italic = true;
      if (format & STRIKE) marks.strike = true;
      if (format & UNDERLINE) marks.underline = true;
      if (format & HIGHLIGHT) marks.highlight = true;
      if (format & CODE) marks.code = true;
      if (link) marks.link = link;
      out.push({ text, marks });
    } else if (child.type === 'link' || child.type === 'autolink') {
      const { url, title, children } = child as SavedLink;
      // An address the editor made clickable by itself is only text.
      out.push(...piecesOf(children, child.type === 'autolink' ? undefined : title ? { url, title } : { url }));
    } else if ('children' in child && child.type !== 'list') out.push(...piecesOf((child as SavedElement).children, link));
  }
  return link ? out : joined(out);
}

export function inlineFrom(pieces: Piece[]): SavedInline[] {
  const out: SavedInline[] = [];
  let open: SavedLink | null = null;
  const pending: Piece[] = joined(pieces);
  for (const [at, piece] of pending.entries()) {
    // A line break inside one link stays in it.
    const link: Link | undefined = piece.text === '\n' && open && sameLink(pending[at + 1]?.marks.link, linkOf(open)) ? linkOf(open) : piece.marks.link;
    if (!link) open = null;
    else if (!open || !sameLink(linkOf(open), link)) {
      open = { ...element, type: 'link', rel: 'noreferrer', target: null, title: link.title ?? null, url: link.url, children: [] } as unknown as SavedLink;
      out.push(open);
    }
    (open ? open.children : out).push(...textNodes(piece));
  }
  return out;
}

const linkOf = (node: SavedLink): Link => (node.title ? { url: node.url, title: node.title } : { url: node.url });

function textNodes({ text, marks }: Piece): SavedInline[] {
  if (text === '\n') return [{ type: 'linebreak', version: 1 }];
  const format = (marks.bold ? BOLD : 0) | (marks.italic ? ITALIC : 0) | (marks.strike ? STRIKE : 0) | (marks.underline ? UNDERLINE : 0) | (marks.highlight ? HIGHLIGHT : 0) | (marks.code ? CODE : 0);
  return text.split(/(\t)/).filter(Boolean).map((part) =>
    part === '\t' ? { detail: 2, format, mode: 'normal', style: '', text: part, type: 'tab', version: 1 } : { detail: 0, format, mode: 'normal', style: '', text: part, type: 'text', version: 1 });
}

export const paragraph = (pieces: Piece[] = []): SavedElement => ({ children: inlineFrom(pieces), ...element, type: 'paragraph', textFormat: 0, textStyle: '' }) as SavedElement;
export const heading = (level: number, pieces: Piece[]): SavedElement => ({ children: inlineFrom(pieces), ...element, type: 'heading', tag: `h${level}` }) as SavedElement;
export const quote = (pieces: Piece[], callout?: Callout): SavedElement => ({ children: inlineFrom(pieces), ...element, type: 'quote', ...(callout ? { $: { callout } } : {}) }) as SavedElement;

/** A quote that begins with a line such as `[!NOTE]` is a note to the reader, as on GitHub and in Obsidian. */
export const CALLOUTS = ['note', 'tip', 'important', 'warning', 'caution'] as const;
export type Callout = (typeof CALLOUTS)[number];
export const isCallout = (value: unknown): value is Callout => CALLOUTS.includes(value as Callout);
export const calloutIn = (line: string | undefined) => {
  const kind = line?.match(/^\[!([a-z]+)\][ \t]*$/i)?.[1]?.toLowerCase();
  return isCallout(kind) ? kind : undefined;
};
export const calloutOf = (node: Saved) => (isCallout(node.$?.callout) ? node.$.callout : undefined);
export const code = (text: string, language: string): SavedElement =>
  ({ children: inlineFrom([{ text, marks: {} }]), ...element, type: 'code', language: language || undefined, theme: undefined }) as SavedElement;
export const divider = (): Saved => ({ type: 'horizontalrule', version: 1 });
export const image = (src: string, alt: string, title = ''): Saved => ({ type: 'image', version: 1, src, alt, ...(title ? { title } : {}) }) as Saved;
export const toggle = (open: boolean, children: Saved[]): SavedElement => ({ children, ...element, type: 'toggle', open }) as SavedElement;
export const documentOf = (children: Saved[]): SavedDocument => ({ format: 1, root: { children, ...element, type: 'root' } as SavedElement });

export type FlatItem = { level: number; kind: SavedList['listType']; number: number; checked: boolean; pieces: Piece[] };

/** Items one below the other become lists in lists, the way Lexical keeps them: an inner list sits in an item of its own. */
export function listsFrom(items: FlatItem[], level = 0): SavedList[] {
  const lists: SavedList[] = [];
  for (let at = 0; at < items.length; ) {
    const item = items[at]!;
    let list = lists.at(-1);
    if (item.level > level && list) {
      let end = at;
      while (end < items.length && items[end]!.level > level) end++;
      for (const inner of listsFrom(items.slice(at, end), level + 1)) list.children.push(row([inner], valueAfter(list), level, list.listType === 'check' ? false : undefined));
      at = end;
      continue;
    }
    if (!list || list.listType !== item.kind) {
      list = { children: [], ...element, type: 'list', listType: item.kind, start: item.kind === 'number' ? item.number : 1, tag: item.kind === 'number' ? 'ol' : 'ul' };
      lists.push(list);
    }
    list.children.push(row(inlineFrom(item.pieces), valueAfter(list), level, item.kind === 'check' ? item.checked : undefined));
    at++;
  }
  return lists;
}

const row = (children: Saved[], value: number, indent: number, checked?: boolean): SavedItem =>
  ({ children, ...element, indent, type: 'listitem', value, ...(checked === undefined ? {} : { checked }) }) as SavedItem;
const isInner = (item: SavedItem) => item.children[0]?.type === 'list';
const valueAfter = (list: SavedList) => {
  const last = list.children.at(-1);
  return last ? last.value + (isInner(last) ? 0 : 1) : list.start;
};

export function itemsOf(list: SavedList, level = 0): FlatItem[] {
  let number = list.start ?? 1;
  const items = list.children.flatMap((item): FlatItem[] => {
    if (isInner(item)) return item.children.flatMap((inner) => (inner.type === 'list' ? itemsOf(inner as SavedList, level + 1) : []));
    return [{ level, kind: list.listType, number: number++, checked: !!item.checked, pieces: piecesOf(item.children) }];
  });
  if (level) return items;
  // An item can be more than one step deeper than the one above it. Markdown has no such thing.
  const above: number[] = [];
  return items.map((item) => {
    while (above.length && above.at(-1)! >= item.level) above.pop();
    return { ...item, level: above.push(item.level) - 1 };
  });
}

/** A short fingerprint of a text. */
export function mark(text: string): string {
  let a = 0xdeadbeef, b = 0x41c6ce57;
  for (let at = 0; at < text.length; at++) {
    const unit = text.charCodeAt(at);
    a = Math.imul(a ^ unit, 2654435761);
    b = Math.imul(b ^ unit, 1597334677);
  }
  a = Math.imul(a ^ (a >>> 16), 2246822507) ^ Math.imul(b ^ (b >>> 13), 3266489909);
  b = Math.imul(b ^ (b >>> 16), 2246822507) ^ Math.imul(a ^ (a >>> 13), 3266489909);
  return (4294967296 * (2097151 & b) + (a >>> 0)).toString(36);
}
