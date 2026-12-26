import { escaped } from '../markdown/html';
import type { ChartKind } from '../markdown/table';
import { t, type Text } from '../texts';
import type { Format } from './format';
import { dateIn, isChecked, linkIn, numberParts } from './values';

// A chart is a table that is drawn. The first column that is not a number names the places, and every column of numbers is a series.
// It looks like the charts of ShellCharts: the same colors, the accent for a single series, values beside a ring.

export type Series = { name: string; column: number; values: (number | null)[] };
export type ChartData = {
  places: string[];
  /** When every place is a day: where it is in time. */
  times: number[] | null;
  series: Series[];
  /** What stands before and after every number, such as `$` or ` %`. */
  unit: [string, string];
  /** Columns of numbers that there was no color for. */
  left: number;
};

/** The colors of ShellCharts, in an order that keeps neighbours apart for color-blind readers. The page sets the variables for light and dark. */
const COLORS = ['#257de0', '#f47230', '#00b894', '#f2a600', '#ee7fac', '#008a17', '#6a4ce2', '#ec4647'];
const color = (at: number, count = 2) => (count === 1 ? `var(--accent, ${COLORS[0]})` : `var(--chart-${at + 1}, ${COLORS[at]})`);

/** Null when the table has nothing to draw. */
export function chartData(headers: readonly string[], rows: readonly (readonly string[])[], columns: readonly Format[]): ChartData | null {
  const cells = headers.map((_, column) => rows.map((row) => (row[column] ?? '').trim()));
  const parts = cells.map((texts, column) => (['checkbox', 'date', 'status', 'image'].includes(columns[column]?.kind ?? '') ? [] : texts.map((text) => numberParts(text))));
  const isNumbers = parts.map((found, column) => {
    const filled = cells[column]!.filter(Boolean).length, count = found.filter(Boolean).length;
    // Years name the places, unless the person says they are numbers.
    if (columns[column]?.kind !== 'number' && filled && cells[column]!.every((text) => !text || /^(?:19|20)\d\d$/.test(text))) return false;
    // One "n/a" among the numbers is a gap. A few numbers among words are no series.
    return count > 0 && count * 2 > filled;
  });
  const words = isNumbers.findIndex((is) => !is), names = words < 0 && headers.length > 1 ? 0 : words;
  const drawn = isNumbers.flatMap((is, column) => (is && column !== names ? [column] : []));
  if (!drawn.length || !rows.length) return null;
  const shown = drawn.slice(0, COLORS.length), found = shown.flatMap((column) => parts[column]!).filter((part) => part !== null);
  const same = (texts: string[]) => (new Set(texts).size === 1 ? texts[0]! : '');
  const dates = names < 0 ? [] : cells[names]!.map(dateIn);
  const times = dates.length > 1 && dates.every((date) => date !== null) ? dates.map((date) => date.getTime()) : null;
  return {
    places: rows.map((_, at) => (names < 0 ? String(at + 1) : placeText(cells[names]![at]!, columns[names]))),
    times: times && new Set(times).size === times.length ? times : null,
    series: shown.map((column) => ({ name: headers[column]!.trim() || t('columnNumber', { number: column + 1 }), column, values: parts[column]!.map((part) => part?.value ?? null) })),
    unit: [same(found.map((part) => part.before)), same(found.map((part) => part.after))],
    left: drawn.length - shown.length,
  };
}

function placeText(text: string, format: Format | undefined) {
  const date = dateIn(text);
  if (date) return new Intl.DateTimeFormat(undefined, { day: 'numeric', month: 'short', ...(date.getUTCFullYear() === new Date().getUTCFullYear() ? {} : { year: 'numeric' }), timeZone: 'UTC' }).format(date);
  if (format?.kind === 'checkbox') return t(isChecked(text) ? 'checked' : 'unchecked');
  return (format?.kind === 'link' ? linkIn(text)?.label : null) ?? text.replace(/\s+/g, ' ');
}

export function valueText({ unit: [before, after] }: Pick<ChartData, 'unit'>, value: number, isShort = false) {
  const number = new Intl.NumberFormat(undefined, isShort && Math.abs(value) >= 1000 ? { notation: 'compact', maximumFractionDigits: 1 } : { maximumFractionDigits: 6 }).format(Math.abs(value));
  return `${value < 0 ? '−' : ''}${before}${number}${after}`;
}

/** Round numbers from below the lowest value to above the highest. */
export function ticks(low: number, high: number, count = 4): number[] {
  if (low === high) [low, high] = low ? [Math.min(0, low), Math.max(0, low)] : [0, 1];
  const rough = (high - low) / count, power = 10 ** Math.floor(Math.log10(rough));
  const step = [1, 2, 2.5, 5, 10].map((one) => one * power).find((one) => one >= rough * 0.999)!;
  const first = Math.floor(low / step + 1e-9), last = Math.ceil(high / step - 1e-9);
  // From whole numbers, so that no tick is 0.30000000000000004.
  return Array.from({ length: last - first + 1 }, (_, at) => Number(((first + at) * step).toPrecision(12)));
}

/** At most eight parts, the largest first. The rest become one, and what is below zero has no place in a whole. */
export function slices({ places, series: [first] }: ChartData): { name: string; value: number }[] {
  const sorted = (first?.values ?? []).flatMap((value, at) => (value && value > 0 ? [{ name: places[at]!, value }] : [])).sort((a, b) => b.value - a.value);
  if (sorted.length <= COLORS.length) return sorted;
  return [...sorted.slice(0, COLORS.length - 1), { name: t('otherParts'), value: sorted.slice(COLORS.length - 1).reduce((sum, one) => sum + one.value, 0) }];
}

const KIND_TEXT: Record<ChartKind, Text> = { bar: 'barChart', line: 'lineChart', area: 'areaChart', pie: 'pieChart' };

/** The chart in words, for VoiceOver and for the picture's name in other apps. */
export function chartName(kind: ChartKind, data: ChartData) {
  const shown = kind === 'pie' ? data.series.slice(0, 1) : data.series, values = shown.flatMap((one) => one.values.filter((value) => value !== null));
  return t('chartName', { kind: t(KIND_TEXT[kind]), names: shown.map((one) => one.name).join(', '), low: valueText(data, Math.min(...values)), high: valueText(data, Math.max(...values)) });
}

export type Drawn = {
  svg: string;
  height: number;
  /** Where each place is, from the left. Empty for a pie, which says every value itself. */
  xs: number[];
  top: number;
  bottom: number;
};

const LETTER = 6.3, LINE = 18, GAP = 2;
const round = (number: number) => Number(number.toFixed(1));
const cut = (text: string, room: number) => {
  const most = Math.max(1, Math.floor(room / LETTER));
  return [...text].length > most ? `${[...text].slice(0, Math.max(1, most - 1)).join('')}…` : text;
};
const word = (x: number, y: number, text: string, more = '') => `<text x="${round(x)}" y="${round(y)}"${more}>${escaped(text)}</text>`;
const paint = (what: string) => `style="${what}"`;
const MUTED = 'fill: currentColor; opacity: 0.65';

/** Names of the series, each beside its color, in as many lines as they need. */
function legend(names: string[], width: number, left: number) {
  let x = left, y = 0;
  const parts = names.map((name, at) => {
    const text = cut(name, width - left - 16), room = 14 + [...text].length * LETTER + 16;
    if (x > left && x + room > width) [x, y] = [left, y + LINE];
    const part = `<circle cx="${round(x + 4)}" cy="${y + 8}" r="4" ${paint(`fill: ${color(at)}`)}/>${word(x + 13, y + 12, text, ` ${paint(MUTED)}`)}`;
    x += room;
    return part;
  });
  return { parts: parts.join(''), height: y + LINE + 8 };
}

/** A bar with round corners at its end and square ones where it starts. */
function bar(x: number, width: number, from: number, to: number, fill: string) {
  const radius = Math.min(4, width / 2, Math.abs(to - from)), turn = to < from ? 1 : -1;
  if (Math.abs(to - from) < 0.5) return '';
  const [left, right] = [round(x), round(x + width)];
  return `<path d="M${left},${round(from)}V${round(to + turn * radius)}Q${left},${round(to)} ${round(x + radius)},${round(to)}H${round(x + width - radius)}Q${right},${round(to)} ${right},${round(to + turn * radius)}V${round(from)}Z" ${paint(`fill: ${fill}`)}/>`;
}

export function drawChart(kind: ChartKind, data: ChartData, width: number): Drawn {
  const height = Math.round(Math.max(180, Math.min(300, width * 0.42)));
  const drawn = kind === 'pie' ? ring(data, width, height) : plot(kind, data, width, height);
  const name = escaped(chartName(kind, data));
  return { ...drawn, svg: `<svg xmlns="http://www.w3.org/2000/svg" role="img" aria-label="${name}" viewBox="0 0 ${width} ${drawn.height}" width="${width}" height="${drawn.height}" style="max-width: 100%; height: auto; font: 11px system-ui, sans-serif">${drawn.svg}</svg>` };
}

function plot(kind: Exclude<ChartKind, 'pie'>, data: ChartData, width: number, plotHeight: number): Drawn {
  const { places, series, times } = data, all = series.flatMap((one) => one.values.filter((value) => value !== null));
  const isStacked = kind === 'area' && series.length > 1 && all.every((value) => value >= 0);
  const totals = places.map((_, at) => series.reduce((sum, one) => sum + (one.values[at] ?? 0), 0));
  const low = Math.min(...all), high = isStacked ? Math.max(...totals) : Math.max(...all);
  // A bar and an area measure from zero. A line may leave it out when it would only flatten what the line says.
  const needsZero = kind !== 'line' || low < 0 || high - low > high * 0.3;
  const marks = ticks(needsZero ? Math.min(0, low) : low, needsZero ? Math.max(0, high) : high);
  const labels = marks.map((mark) => valueText(data, mark, Math.max(...marks.map(Math.abs)) >= 10_000));
  const names = series.length > 1 ? legend(series.map((one) => one.name), width, 0) : { parts: '', height: 0 };
  const left = Math.ceil(Math.max(...labels.map((label) => [...label].length)) * LETTER) + 10, right = width - 6;
  const top = names.height + 8, bottom = top + plotHeight - 24;
  const y = (value: number) => bottom - ((value - marks[0]!) / (marks.at(-1)! - marks[0]!)) * (bottom - top);
  const slot = (right - left) / places.length;
  const [first, last] = times ? [Math.min(...times), Math.max(...times)] : [0, 0];
  const isInTime = kind !== 'bar' && !!times;
  // Bars stand in the middle of their place. A line goes from edge to edge, with room for a dot.
  const xs = places.map((_, at) =>
    kind === 'bar' ? left + slot * (at + 0.5)
      : places.length === 1 ? (left + right) / 2
        : left + 6 + (isInTime ? (times[at]! - first) / (last - first) : at / (places.length - 1)) * (right - left - 12));
  const base = y(Math.max(marks[0]!, Math.min(0, marks.at(-1)!)));

  const grid = marks.map((mark, at) =>
    `<path d="M${left},${round(y(mark))}H${right}" ${paint(`stroke: currentColor; stroke-width: 1; opacity: ${mark === 0 ? 0.35 : 0.13}`)}/>${word(left - 8, y(mark) + 4, labels[at]!, ` text-anchor="end" ${paint(`${MUTED}; font-variant-numeric: tabular-nums`)}`)}`).join('');

  let shapes = '';
  if (kind === 'bar') {
    const wide = Math.min(24, (slot * 0.7 - GAP * (series.length - 1)) / series.length), thick = Math.max(1, wide);
    const whole = thick * series.length + GAP * (series.length - 1);
    shapes = places.map((_, at) => series.map((one, index) => {
      const value = one.values[at];
      return value ? bar(xs[at]! - whole / 2 + index * (thick + GAP), thick, base, y(value), color(index, series.length)) : '';
    }).join('')).join('');
  } else {
    const order = places.map((_, at) => at).sort((a, b) => xs[a]! - xs[b]!);
    const floor = places.map(() => 0);
    shapes = series.map((one, index) => {
      const fill = color(index, series.length);
      if (isStacked) {
        const under = [...floor];
        order.forEach((at) => (floor[at]! += one.values[at] ?? 0));
        const over = order.map((at) => `${round(xs[at]!)},${round(y(floor[at]!))}`), back = order.toReversed().map((at) => `${round(xs[at]!)},${round(y(under[at]!))}`);
        return `<path d="M${over.join('L')}L${back.join('L')}Z" ${paint(`fill: ${fill}; opacity: 0.28`)}/><path d="M${over.join('L')}" ${paint(`fill: none; stroke: ${fill}; stroke-width: 2; stroke-linejoin: round; stroke-linecap: round`)}/>`;
      }
      // An empty cell is a gap in the line, not a zero.
      const runs: number[][] = [[]];
      for (const at of order) if (one.values[at] === null) runs.push([]); else runs.at(-1)!.push(at);
      const parts = runs.filter((run) => run.length).map((run) => {
        const line = run.map((at) => `${round(xs[at]!)},${round(y(one.values[at]!))}`).join('L');
        const wash = kind === 'area' || series.length === 1 ? `<path d="M${round(xs[run[0]!]!)},${round(base)}L${line}L${round(xs[run.at(-1)!]!)},${round(base)}Z" ${paint(`fill: ${fill}; opacity: 0.1`)}/>` : '';
        return `${wash}<path d="M${line}" ${paint(`fill: none; stroke: ${fill}; stroke-width: 2; stroke-linejoin: round; stroke-linecap: round`)}/>`;
      });
      const end = order.findLast((at) => one.values[at] !== null);
      const dots = runs.filter((run) => run.length === 1).flat().concat(end === undefined ? [] : [end]);
      return parts.join('') + [...new Set(dots)].map((at) => `<circle cx="${round(xs[at]!)}" cy="${round(y(one.values[at]!))}" r="4" ${paint(`fill: ${fill}; stroke: var(--surface, transparent); stroke-width: 2; paint-order: stroke`)}/>`).join('');
    }).join('');
  }

  // As many names as fit side by side. They stay level, and one that is too long is cut.
  const longest = Math.max(...places.map((place) => [...place].length)) * LETTER, room = isInTime ? (right - left) / Math.max(1, places.length - 1) : slot;
  const each = Math.max(1, Math.ceil(Math.min(longest + 10, 96) / room));
  let free = 0;
  const under = xs.map((x, at) => ({ x, at })).sort((a, b) => a.x - b.x).flatMap(({ x, at }, index) => {
    if (index % each) return [];
    const text = cut(places[at]!, Math.max(room * each - 6, 28)), half = ([...text].length * LETTER) / 2;
    const middle = Math.max(half, Math.min(width - half, x));
    if (middle - half < free) return [];
    free = middle + half + 6;
    return [word(middle, bottom + 18, text, ` text-anchor="middle" ${paint(MUTED)}`)];
  }).join('');
  return { svg: names.parts + grid + shapes + under, height: bottom + 26, xs, top, bottom };
}

function ring(data: ChartData, width: number, height: number): Drawn {
  const parts = slices(data), total = parts.reduce((sum, one) => sum + one.value, 0);
  const size = Math.min(height, 220, width * 0.45), radius = size / 2, inner = radius * 0.6, rows = parts.length * 22, whole = Math.max(size, rows);
  const [cx, cy] = [radius, whole / 2];
  const point = (angle: number, far: number) => `${round(cx + Math.sin(angle) * far)},${round(cy - Math.cos(angle) * far)}`;
  let from = 0;
  const wedges = parts.map(({ value }, at) => {
    const share = value / total, to = from + share * Math.PI * 2, start = from;
    from = to;
    const fill = paint(`fill: ${color(at)}`);
    if (share > 0.9999) return `<path fill-rule="evenodd" d="M${point(0, radius)}A${round(radius)},${round(radius)} 0 1 1 ${point(Math.PI, radius)}A${round(radius)},${round(radius)} 0 1 1 ${point(0, radius)}ZM${point(0, inner)}A${round(inner)},${round(inner)} 0 1 1 ${point(Math.PI, inner)}A${round(inner)},${round(inner)} 0 1 1 ${point(0, inner)}Z" ${fill}/>`;
    // The same gap inside and outside, so that the parts stand apart by a line and not by a wedge.
    const far = Math.min(GAP / 2 / radius, (to - start) / 3), near = Math.min(GAP / 2 / inner, (to - start) / 3), large = share > 0.5 ? 1 : 0;
    return `<path d="M${point(start + far, radius)}A${round(radius)},${round(radius)} 0 ${large} 1 ${point(to - far, radius)}L${point(to - near, inner)}A${round(inner)},${round(inner)} 0 ${large} 0 ${point(start + near, inner)}Z" ${fill}/>`;
  }).join('');
  const sum = valueText(data, Number(total.toPrecision(12)), total >= 10_000);
  const middle = `${word(cx, cy + 1, sum, ` text-anchor="middle" ${paint(`fill: currentColor; font-size: ${Math.min(17, (inner * 1.7) / Math.max(3, [...sum].length) / 0.58)}px; font-weight: 600`)}`)}${word(cx, cy + 16, t('total'), ` text-anchor="middle" ${paint(MUTED)}`)}`;
  // The values stand beside the ring, so that nobody has to compare angles.
  const left = size + 28, top = (whole - rows) / 2, percent = new Intl.NumberFormat(undefined, { style: 'percent', maximumFractionDigits: 0 });
  const values = parts.map((one) => valueText(data, one.value)), shares = parts.map((one) => (one.value / total < 0.01 ? `<${percent.format(0.01)}` : percent.format(one.value / total)));
  const widest = (texts: string[]) => Math.max(...texts.map((text) => [...text].length)) * LETTER, room = Math.min(width, left + 340);
  const shareAt = room - 2, valueAt = shareAt - widest(shares) - 14, nameRoom = valueAt - widest(values) - 12 - left - 14;
  const table = parts.map((one, at) => {
    const y = top + at * 22 + 11;
    return `<circle cx="${left + 4}" cy="${round(y)}" r="4" ${paint(`fill: ${color(at)}`)}/>${word(left + 14, y + 4, cut(one.name, nameRoom), ` ${paint('fill: currentColor')}`)}${word(valueAt, y + 4, values[at]!, ` text-anchor="end" ${paint('fill: currentColor; font-weight: 600; font-variant-numeric: tabular-nums')}`)}${word(shareAt, y + 4, shares[at]!, ` text-anchor="end" ${paint(`${MUTED}; font-variant-numeric: tabular-nums`)}`)}`;
  }).join('');
  return { svg: `<g transform="translate(0 4)">${wedges}${middle}${table}</g>`, height: Math.ceil(whole) + 8, xs: [], top: 4, bottom: whole + 4 };
}

/** Whether this kind has anything to show. A pie needs a value above zero. */
export const canDraw = (kind: ChartKind, data: ChartData | null): data is ChartData => !!data && (kind !== 'pie' || slices(data).length > 0);
export const seriesColor = color;
