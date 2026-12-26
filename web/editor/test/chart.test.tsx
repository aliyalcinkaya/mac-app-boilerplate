import { pause } from './dom';
import { afterEach, beforeEach, describe, expect, test } from 'bun:test';
import { createRef } from 'react';
import { flushSync } from 'react-dom';
import { createRoot, type Root } from 'react-dom/client';

import { App } from '../app';
import { readMarkdown, writeMarkdown } from '../markdown/blocks';
import { documentHtml } from '../markdown/html';
import { insertBlock } from '../actions';
import { Session } from '../session';
import { canDraw, chartData, drawChart, slices, ticks, valueText } from '../table/chart';
import type { Finder } from '../tools/find';

const SALES = '| Month | Shop | Web |\n|---|---|---|\n| May | $1,200 | $900 |\n| June | $1,900 | n/a |\n| July | $1.5k | $2,400 |';
const data = (headers: string[], rows: string[][]) => chartData(headers, rows, [])!;

describe('a chart in Markdown', () => {
  test('is a comment above its table, and reads back the same', () => {
    for (const kind of ['bar', 'line', 'area', 'pie']) {
      const text = `Before\n\n<!-- chart: ${kind} -->\n${SALES}\n\nafter`, note = readMarkdown(text);
      expect(note.root.children.map((one) => one.type)).toEqual(['paragraph', 'table', 'paragraph']);
      expect(writeMarkdown(note)).toBe(text);
    }
  });
  test('a comment that is not about a chart, or has no table below it, stays as it is', () => {
    for (const text of [`<!-- chart: radar -->\n${SALES}`, `<!-- chart: bar -->\n\n${SALES}`, '<!-- chart: bar -->\ntext', '<!-- chart: bar -->']) {
      const note = readMarkdown(text);
      expect(note.root.children[0]!.type).toBe('code');
      expect(writeMarkdown(note)).toBe(text);
    }
  });
  test('is a picture with its numbers in HTML', () => {
    const html = documentHtml(readMarkdown(`<!-- chart: bar -->\n${SALES}`));
    expect(html).toContain('<figure><svg');
    expect(html).toContain('Bar chart: Shop, Web. From $900 to $2,400.');
    expect(html).toContain('<details><summary>Numbers</summary>');
    expect(documentHtml(readMarkdown('<!-- chart: bar -->\n| a | b |\n|---|---|\n| x | y |'))).not.toContain('svg');
  });
});

describe('what a table says', () => {
  test('words name the places, numbers are series, and one gap is a gap', () => {
    const found = data(['Month', 'Shop', 'Web'], [['May', '$1,200', '$900'], ['June', '$1,900', 'n/a'], ['July', '$1.5k', '$2,400']]);
    expect(found.places).toEqual(['May', 'June', 'July']);
    expect(found.series.map((one) => [one.name, one.values])).toEqual([['Shop', [1200, 1900, 1500]], ['Web', [900, null, 2400]]]);
    expect(valueText(found, -1200)).toBe('−$1,200');
  });
  test('years name the places', () => {
    const found = data(['Year', 'People'], [['2024', '10'], ['2025', '12']]);
    expect([found.places, found.series.length]).toEqual([['2024', '2025'], 1]);
  });
  test('nothing to draw is no chart', () => {
    expect(chartData(['a', 'b'], [['x', 'y']], [])).toBeNull();
    expect(chartData(['a', 'b'], [], [])).toBeNull();
    expect(canDraw('pie', data(['a', 'b'], [['x', '-1'], ['y', '0']]))).toBe(false);
  });
  test('the axis has round numbers around the values', () => {
    expect(ticks(0, 24)).toEqual([0, 10, 20, 30]);
    expect(ticks(-3, 7)).toEqual([-5, -2.5, 0, 2.5, 5, 7.5]);
    expect(ticks(0, 0.3)).toEqual([0, 0.1, 0.2, 0.3]);
    expect(ticks(5, 5)[0]).toBe(0);
  });
  test('a pie has at most eight parts, and the rest are one', () => {
    const parts = slices(data(['a', 'b'], Array.from({ length: 12 }, (_, at) => [`p${at}`, String(at + 1)])));
    expect(parts.length).toBe(8);
    expect(parts.at(-1)).toEqual({ name: 'Other', value: 1 + 2 + 3 + 4 + 5 });
  });
  test('a name cannot become part of the page', () => {
    for (const kind of ['bar', 'line', 'area', 'pie'] as const) {
      expect(drawChart(kind, data(['<b>', '"><script>'], [['<img src=x onerror=1>', '1'], ['b', '2']]), 400).svg).not.toMatch(/<(?:b|script|img)[ >]/);
    }
  });
  test('no chart holds a number that is none', () => {
    const tables = [[['a', '1']], [['a', '0'], ['b', '0']], [['a', '-5'], ['b', '-2']], [['2026-01-01', '1'], ['2026-03-01', '2']], [['a', '1e9'], ['b', '0.001']]];
    for (const rows of tables) for (const kind of ['bar', 'line', 'area', 'pie'] as const) {
      const found = data(['x', 'y'], rows);
      if (canDraw(kind, found)) expect(drawChart(kind, found, 400).svg).not.toMatch(/NaN|Infinity|undefined/);
    }
  });
});

describe('a chart on the page', () => {
  let session: Session, root: Root, saved: string;
  const act = async (action: () => void) => {
    flushSync(action);
    await pause(20);
  };
  const markdown = () => (session.flush(), saved);
  const text = (name: string) => [...document.querySelectorAll<HTMLElement>(name)];
  beforeEach(async () => {
    document.body.innerHTML = '<div id="editor"></div>';
    session = new Session((name, value: any) => void (name === 'changed' && (saved = value.markdown)));
    root = createRoot(document.getElementById('editor')!);
    await act(() => root.render(<App session={session} settings={{}} finder={createRef<Finder>()} />));
  });
  afterEach(() => act(() => root.unmount()));

  test('shows the chart, and its table once asked', async () => {
    await act(() => session.load({ id: 'a', markdown: `<!-- chart: line -->\n${SALES}` }));
    expect(text('.chart svg[role="img"]').length).toBe(1);
    expect(text('table').length).toBe(0);
    await act(() => text('.chart-table')[0]!.click());
    expect(text('table').length).toBe(1);
    // Only how it looks here has changed.
    expect(markdown()).toBe(`<!-- chart: line -->\n${SALES}`);
  });
  test('a new one has numbers to write over', async () => {
    await act(() => session.load({ id: 'a', markdown: '' }));
    await act(() => insertBlock(session.editor, 'chart'));
    expect(text('.chart svg[role="img"]').length).toBe(1);
    expect(text('table').length).toBe(1);
    expect(markdown()).toStartWith('<!-- chart: bar -->\n| Month | Value |');
  });
  test('who may only read can still see the numbers', async () => {
    await act(() => session.load({ id: 'a', markdown: `<!-- chart: bar -->\n${SALES}`, editable: false }));
    await act(() => text('.chart-table')[0]!.click());
    expect(text('table').length).toBe(1);
  });
});
