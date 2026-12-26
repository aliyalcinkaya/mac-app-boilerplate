import { isFileLink, isLink, isShown, isShownPicture, mediaOf, webVideo } from '../addresses';
import { canDraw, chartData, drawChart } from '../table/chart';
import type { Chart } from '../table/format';
import { dateText, imageIn, isChecked, linkIn, numberText, type Kind } from '../table/values';
import { t } from '../texts';
import { calloutOf, inlineFrom, type Saved, type SavedDocument, type SavedElement, type SavedItem, type SavedLink, type SavedList, type SavedTable, type SavedText } from './document';
import { readInline } from './inline';
import type { Align } from './table';

// The document as clean HTML, for export, print and the clipboard.

const ENTITY: Record<string, string> = { '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' };
export const escaped = (text: string) => text.replace(/[&<>"']/g, (sign) => ENTITY[sign]!);

/** In the order of Lexical's format bits. Two of them are for small raised and lowered letters, which the editor does not offer. */
const TAGS = ['strong', 'em', 's', 'u', 'code', '', '', 'mark'];

function inline(nodes: readonly Saved[]): string {
  return nodes.map((node) => {
    if (node.type === 'linebreak') return '<br>';
    if ('text' in node) {
      const { text, format, style } = node as SavedText;
      const size = style?.match(/font-size:\s*(\d+px)/)?.[1];
      const marked = TAGS.reduce((inside, tag, bit) => (tag && format & (1 << bit) ? `<${tag}>${inside}</${tag}>` : inside), escaped(text));
      return size ? `<span style="font-size: ${size}">${marked}</span>` : marked;
    }
    const inside = 'children' in node ? inline((node as SavedElement).children) : '';
    const { url } = node as SavedLink;
    return (node.type === 'link' || node.type === 'autolink') && (isLink(url) || isFileLink(url)) ? `<a href="${escaped(url)}">${inside}</a>` : inside;
  }).join('');
}

const picture = (src: string, alt: string) => (isShownPicture(src) || isLink(src) ? `<img src="${escaped(src)}" alt="${escaped(alt)}">` : escaped(alt));

/** A photo, film or sound. A video of a web site is a link, because its player refuses to run in a file on a disk. */
export function mediaHtml(src: string, alt: string): string {
  const video = webVideo(src), kind = mediaOf(src);
  if (video) return `<a href="${escaped(src)}">${escaped(alt || src)}</a>`;
  if (kind === 'photo' || !(isShown(src) || isLink(src))) return picture(src, alt);
  const tag = kind === 'sound' ? 'audio' : 'video';
  return `<${tag} controls src="${escaped(src)}" aria-label="${escaped(alt)}"></${tag}>`;
}

export function cellHtml(text: string, kind: Kind = 'text'): string {
  const image = kind === 'image' ? imageIn(text) : null, link = kind === 'link' ? linkIn(text) : null;
  if (image) return picture(image.src, image.alt);
  if (link) return `<a href="${escaped(link.url)}">${escaped(link.label)}</a>`;
  switch (kind) {
    case 'checkbox': return isChecked(text) ? '☑' : '☐';
    case 'number': return escaped(numberText(text));
    case 'date': return escaped(dateText(text));
    case 'status': return escaped(text);
    default: return inline(inlineFrom(readInline(text)));
  }
}

type Column = { kind?: Kind; align?: Align };
export function tableHtml(headers: readonly string[], rows: readonly (readonly string[])[], head = true, columns: readonly Column[] = []): string {
  const row = (cells: readonly string[], tag: 'th' | 'td') =>
    `<tr>${cells.map((cell, at) => {
      const align = columns[at]?.align ?? (tag === 'td' && columns[at]?.kind === 'number' ? 'right' : '');
      return `<${tag}${align ? ` style="text-align: ${align}"` : ''}>${cellHtml(cell, tag === 'td' ? columns[at]?.kind : 'text')}</${tag}>`;
    }).join('')}</tr>`;
  const first = row(headers, head ? 'th' : 'td'), rest = rows.map((cells) => row(cells, 'td')).join('');
  return head ? `<table><thead>${first}</thead><tbody>${rest}</tbody></table>` : `<table><tbody>${first}${rest}</tbody></table>`;
}

function list(node: SavedList): string {
  const items: string[] = [];
  for (const item of node.children as SavedItem[]) {
    const inner = item.children.filter((child) => child.type === 'list').map((child) => list(child as SavedList)).join('');
    // Lexical keeps an inner list in an item of its own; HTML puts it in the one above.
    if (inner && items.length) items[items.length - 1] += inner;
    else {
      const box = node.listType === 'check' && !inner ? `<input type="checkbox" disabled${item.checked ? ' checked' : ''}> ` : '';
      items.push(box + inline(item.children.filter((child) => child.type !== 'list')) + inner);
    }
  }
  const start = node.listType === 'number' && node.start !== 1 ? ` start="${node.start}"` : '';
  return `<${node.tag}${start}${node.listType === 'check' ? ' class="checks"' : ''}>${items.map((item) => `<li>${item}</li>`).join('')}</${node.tag}>`;
}

function block(node: Saved): string {
  const { children = [], indent = 0 } = node as Partial<SavedElement> & { indent?: number };
  const shift = indent ? ` style="margin-left: ${indent * 2}em"` : '';
  switch (node.type) {
    case 'heading': {
      const { tag } = node as unknown as { tag: string };
      return /^h[1-6]$/.test(tag) ? `<${tag}${shift}>${inline(children)}</${tag}>` : `<p>${inline(children)}</p>`;
    }
    case 'quote': {
      const kind = calloutOf(node);
      return kind ? `<blockquote class="callout ${kind}"><strong>${escaped(t(kind))}</strong><br>${inline(children)}</blockquote>` : `<blockquote>${inline(children)}</blockquote>`;
    }
    case 'code': return `<pre><code>${inline(children).replaceAll('<br>', '\n')}</code></pre>`;
    case 'horizontalrule': return '<hr>';
    case 'image': {
      const { src, alt } = node as unknown as { src: string; alt: string };
      const isNamed = alt && !webVideo(src) && mediaOf(src) !== 'photo';
      return `<figure>${mediaHtml(src, alt)}${isNamed ? `<figcaption>${escaped(alt)}</figcaption>` : ''}</figure>`;
    }
    case 'list': return list(node as SavedList);
    case 'table': {
      const { headers, rows, $ } = node as SavedTable;
      const format = $?.tableFormat as { headerRow?: boolean; column?: Column[]; chart?: Chart } | undefined;
      const table = tableHtml(headers, rows, format?.headerRow !== false, format?.column);
      const data = format?.chart ? chartData(headers, rows, format.column ?? []) : null;
      if (!format?.chart || !canDraw(format.chart.kind, data)) return table;
      const chart = `<figure>${drawChart(format.chart.kind, data, 640).svg}</figure>`;
      return chart + (format.chart.table ? `\n${table}` : `\n<details><summary>${escaped(t('chartNumbers'))}</summary>\n${table}\n</details>`);
    }
    case 'toggle': {
      const [title, ...body] = children;
      return `<details${(node as unknown as { open: boolean }).open ? ' open' : ''}><summary>${title && 'children' in title ? inline((title as SavedElement).children) : ''}</summary>\n${body.map(block).join('\n')}\n</details>`;
    }
    default: return `<p${shift}>${inline(children)}</p>`;
  }
}

export const documentHtml = (document: SavedDocument) => document.root.children.map(block).join('\n');
