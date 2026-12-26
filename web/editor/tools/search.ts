import { showOpen } from '../blocks/toggle';

const BLOCKS = 'p,li,h1,h2,h3,h4,h5,h6,blockquote,pre,td,th';
/** Pieces of the page that are not part of the text. */
const CONTROLS = 'button,input,textarea,.hint,.photo-card,.video-card,.player,.chart';

type Letter = { node: Text; at: number };
type Run = { text: string; letters: (Letter | null)[] };

const plain = (text: string) => text.normalize('NFD').replace(/\p{M}/gu, '').toLowerCase();

/** The writing of each block, with the place of every letter. Case and accents are gone. */
function runsIn(root: Element): Run[] {
  const runs = new Map<Element, Run>();
  const walker = document.createTreeWalker(root, NodeFilter.SHOW_TEXT | NodeFilter.SHOW_ELEMENT, (node) =>
    node instanceof Element ? (node.matches(CONTROLS) ? NodeFilter.FILTER_REJECT : node.tagName === 'BR' ? NodeFilter.FILTER_ACCEPT : NodeFilter.FILTER_SKIP) : NodeFilter.FILTER_ACCEPT);
  while (walker.nextNode()) {
    const node = walker.currentNode, block = node.parentElement!.closest(BLOCKS) ?? root;
    let run = runs.get(block);
    if (!run) runs.set(block, (run = { text: '', letters: [] }));
    if (!(node instanceof Text)) {
      run.text += '\n';
      run.letters.push(null);
      continue;
    }
    let at = 0;
    for (const letter of node.data) {
      const simple = plain(letter);
      run.text += simple;
      for (let unit = 0; unit < simple.length; unit++) run.letters.push({ node, at });
      at += letter.length;
    }
  }
  return [...runs.values()];
}

export function matchesIn(root: Element, wanted: string): Range[] {
  const query = plain(wanted);
  if (!query) return [];
  return runsIn(root).flatMap(({ text, letters }) => {
    const found: Range[] = [];
    for (let at = text.indexOf(query); at >= 0; at = text.indexOf(query, at + query.length)) {
      const first = letters[at], last = letters[at + query.length - 1];
      if (!first || !last) continue;
      const range = document.createRange();
      range.setStart(first.node, first.at);
      range.setEnd(last.node, last.at + String.fromCodePoint(last.node.data.codePointAt(last.at)!).length);
      found.push(range);
    }
    return found;
  });
}

/** Opens what hides this place and brings it into view. */
export function reveal(range: Range) {
  const place = range.startContainer.parentElement;
  for (let toggle = place?.closest('.toggle'); toggle; toggle = toggle.parentElement?.closest('.toggle')) showOpen(toggle, true);
  place?.scrollIntoView({ block: 'center', inline: 'nearest' });
}
