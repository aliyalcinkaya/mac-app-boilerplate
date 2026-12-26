/** Colors text without touching the document. The names are the ones in `::highlight()` in style.css. */
export function paint(name: 'chosen' | 'found' | 'current', ranges: Range[]) {
  if (typeof Highlight === 'undefined') return;
  if (ranges.length) CSS.highlights.set(name, new Highlight(...ranges));
  else CSS.highlights.delete(name);
}
