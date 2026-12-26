import './dom';
import { afterEach, describe, expect, test } from 'bun:test';
import { Glob } from 'bun';

import { completeAddress, isLink, isShownPicture } from '../addresses';
import { cellHtml, documentHtml, tableHtml } from '../markdown/html';
import { readMarkdown } from '../markdown/blocks';
import { tableAt } from '../markdown/table';
import { tidied } from '../blocks/paste';
import { onNotice } from '../notice';
import { cellsIn, isRefused, ONE_CELL, tableInTabs, tablesInHtml, tabsFrom } from '../table/clipboard';
import { settled } from '../table/format';
import { markCell } from '../table/marks';
import { compareCells, EMPTY, matches, movedColumn, shownRows, valuesIn } from '../table/sorting';
import { dateIn, dateText, imageIn, imageText, isChecked, linkIn, linkText, numberText, numberValue, today } from '../table/values';
import { setTexts, t } from '../texts';
import english from '../texts.json';
import { matchesIn } from '../tools/search';

const data = (types: Record<string, string>) => ({ getData: (type: string) => types[type] ?? '' });

describe('texts', () => {
  afterEach(() => setTexts());
  test('the app replaces some, the rest stays English', () => {
    setTexts({ bold: 'Fett', matchOf: '{count} mal, {number}.', nonsense: 'x' });
    expect(t('bold')).toBe('Fett');
    expect(t('matchOf', { number: 2, count: 9 })).toBe('9 mal, 2.');
    expect(t('italic')).toBe(english.italic);
  });
  test('every text is used, and none has a dash or an ellipsis for a mark', async () => {
    let source = '';
    for await (const path of new Glob('**/*.{ts,tsx}').scan(`${import.meta.dir}/..`)) if (!path.includes('test')) source += await Bun.file(`${import.meta.dir}/../${path}`).text();
    expect(Object.keys(english).filter((key) => !new RegExp(`['"]${key}['"]`).test(source))).toEqual([]);
    expect(Object.values(english).filter((text) => /[–—]|\s-\s/.test(text) || !text.trim())).toEqual([]);
  });
});

test('addresses', () => {
  for (const good of ['https://example.com', 'http://localhost:3000/a', 'mailto:a@example.com']) expect(isLink(good)).toBe(true);
  for (const bad of ['', 'javascript:alert(1)', 'data:text/html,x', 'file:///etc', 'https://a:b@example.com', 'two words', 'mailto:', 'other.md']) expect(isLink(bad)).toBe(false);
  expect(completeAddress(' example.com/a ')).toBe('https://example.com/a');
  expect(completeAddress('localhost:8080')).toBe('https://localhost:8080');
  expect(completeAddress('name@example.com')).toBe('mailto:name@example.com');
  for (const bad of ['word', 'javascript:alert(1)', 'a b.com', '']) expect(completeAddress(bad)).toBeNull();
  for (const good of ['files/a.png', 'data:image/png;base64,AA', 'blob:x']) expect(isShownPicture(good)).toBe(true);
  for (const bad of ['https://example.com/a.png', '//example.com/a.png', '../a.png', 'files/../../a', 'data:text/html,x', 'file:///a.png', 'ht\ntps://example.com/a.png', '\thttps://example.com/a.png', ' https://example.com/a.png', '/\t/example.com/a.png', '\\\\example.com/a.png', '/\\example.com/a.png']) expect(isShownPicture(bad)).toBe(false);
});

describe('typed cells', () => {
  test('numbers', () => {
    expect(['1200', '1,200.5', '-3', '$1,200', '12%', '2k', '.5'].map((text) => numberValue(text, 'en'))).toEqual([1200, 1200.5, -3, 1200, 12, 2000, 0.5]);
    expect(['1.200', '1.200,5', '1 200'.replace(' ', '\u00a0')].map((text) => numberValue(text, 'de'))).toEqual([1200, 1200.5, 1200]);
    expect(['twelve', '1-2', '1,2,3.4.5', ''].map((text) => numberValue(text, 'en'))).toEqual([null, null, null, null]);
    expect(numberText('$1200', 'en')).toBe('$1,200');
    expect(numberText('about 3', 'en')).toBe('about 3');
  });
  test('dates', () => {
    expect(dateIn('2026-02-30')).toBeNull();
    expect(dateText('2026-05-01', 'en-GB')).toBe('1 May 2026');
    expect(dateText('soon', 'en')).toBe('soon');
    expect(today(new Date(2026, 0, 5, 23, 59))).toBe('2026-01-05');
  });
  test('pasted dates and check boxes change only what is clear', () => {
    const date = (text: string) => settled({ kind: 'date' }, text), check = (text: string) => settled({ kind: 'checkbox' }, text);
    for (const text of ['5 May 2026', 'May 5, 2026', 'may 05 2026', '5. May 2026', '5-May-2026', 'Tue, May 5, 2026', 'Tuesday 5 May 2026', ' 2026-05-05 ']) expect(date(text)).toBe('2026-05-05');
    expect(['Sept 5, 2026', 'Sep. 5, 2026', '29 February 2028'].map(date)).toEqual(['2026-09-05', '2026-09-05', '2028-02-29']);
    for (const text of ['May 5-7, 2026', 'Maybe 2026', 'Maybe 5, 2026', 'May 2026', 'Marketing 2026', 'Room 1204', 'TBD 2026', '31 Feb 2026', '5 May 2026 14:30', '05/06/2026', '']) expect(date(text)).toBe(text);
    expect(['yes', 'TRUE', ' [x] ', 'No', '0', '', '[ ]'].map(check)).toEqual(['[x]', '[x]', '[x]', '[ ]', '[ ]', '[ ]', '[ ]']);
    expect(['done', ' not yet '].map(check)).toEqual(['done', 'not yet']);
  });
  test('check boxes, links and photos', () => {
    expect(['x', 'Yes', ' [x] ', '1'].every(isChecked)).toBe(true);
    expect(['', 'no', '[ ]'].some(isChecked)).toBe(false);
    expect(linkIn('[A \\] b](https://example.com)')).toEqual({ label: 'A ] b', url: 'https://example.com' });
    expect(linkIn('https://example.com/')).toEqual({ label: 'example.com', url: 'https://example.com/' });
    expect(linkIn('[a](javascript:x)')).toBeNull();
    expect(linkIn(linkText('odd ](*) name', 'example.com'))).toEqual({ label: 'odd ](*) name', url: 'https://example.com' });
    expect(imageIn(imageText('a cat', 'files/cat.png'))).toEqual({ alt: 'a cat', src: 'files/cat.png' });
    expect(imageIn('just words')).toBeNull();
    expect(imageText('x', 'javascript:alert(1)')).toBe('');
  });
});

describe('sorting and filters', () => {
  const rows = [['Dig', '10', 'Open'], ['plant', '', 'Done'], ['Öl', '9', 'other'], ['Dig 10', '-1', ''], ['Dig 9', 'x', 'open']];
  const status = { kind: 'status' as const, options: [{ label: 'Done', color: 'green' as const }, { label: 'Open', color: 'blue' as const }] };
  const columns = [{}, { kind: 'number' as const }, status];
  const names = (at: number[]) => at.map((row) => rows[row]![0]);
  test('sorts by kind, with empty cells last both ways', () => {
    expect(names(shownRows(rows, columns, { column: 0, direction: 'up' }, []))).toEqual(['Dig', 'Dig 9', 'Dig 10', 'Öl', 'plant']);
    expect(names(shownRows(rows, columns, { column: 1, direction: 'up' }, []))).toEqual(['Dig 10', 'Öl', 'Dig', 'Dig 9', 'plant']);
    expect(names(shownRows(rows, columns, { column: 1, direction: 'down' }, [])).at(-1)).toBe('plant');
    expect(names(shownRows(rows, columns, { column: 2, direction: 'up' }, []))).toEqual(['plant', 'Dig', 'Dig 9', 'Öl', 'Dig 10']);
    expect(compareCells('x', '', { kind: 'checkbox' }, 'up')).toBeLessThan(0);
  });
  test('filters', () => {
    expect(names(shownRows(rows, columns, null, [{ column: 2, kind: 'values', values: ['Open', EMPTY] }]))).toEqual(['Dig', 'Dig 10', 'Dig 9']);
    expect(names(shownRows(rows, columns, null, [{ column: 1, kind: 'filled' }, { column: 0, kind: 'contains', text: 'dig 1' }]))).toEqual(['Dig 10']);
    expect(matches('[Site](https://example.com)', { column: 0, kind: 'contains', text: 'site' }, { kind: 'link' })).toBe(true);
    expect(valuesIn(rows, 2, status).map((value) => value.toLowerCase())).toEqual(['done', 'open', 'other', '']);
  });
  test('they stay with their column', () => {
    expect([0, 1, 2, 3].map((column) => movedColumn(column, 'move', 0, 2))).toEqual([2, 0, 1, 3]);
    expect([0, 1, 2, 3].map((column) => movedColumn(column, 'move', 3, 1))).toEqual([0, 2, 3, 1]);
    expect([0, 1, 2].map((column) => movedColumn(column, 'delete', 1))).toEqual([0, null, 1]);
    expect([0, 1, 2].map((column) => movedColumn(column, 'before', 1))).toEqual([0, 2, 3]);
    expect([0, 1, 2].map((column) => movedColumn(column, 'duplicate', 1))).toEqual([0, 1, 3]);
  });
});

describe('the clipboard', () => {
  test('cells with tabs, quotes and line breaks come back', () => {
    const cells = [['a "b"', 'c\nd'], ['e\tf', '']];
    expect(cellsIn(data({ 'text/plain': tabsFrom(cells) }))).toEqual({ cells, isTable: true });
  });
  test('one cell comes back as it was', () => {
    expect(cellsIn(data({ 'text/plain': '"a"\nb', [ONE_CELL]: '"a"\nb' }))).toEqual({ cells: [['"a"\nb']], isTable: false });
    expect(cellsIn(data({ 'text/plain': 'a\nb' }))).toEqual({ cells: [['a'], ['b']], isTable: false });
  });
  test('a quote sign that opens nothing is only a sign', () => {
    expect(tableInTabs('Item\tSize\nTV\t"55\nLamp\t"20\nChair\t3')).toEqual({ headers: ['Item', 'Size'], rows: [['TV', '"55'], ['Lamp', '"20'], ['Chair', '3']] });
    expect(cellsIn(data({ 'text/plain': '"Big" shelf\tone\nLamp\ttwo' }))?.cells).toEqual([['"Big" shelf', 'one'], ['Lamp', 'two']]);
    expect(cellsIn(data({ 'text/plain': '"Well," she said.' }))?.cells).toEqual([['"Well," she said.']]);
  });
  test('many lines in quotes are read quickly', () => {
    const start = process.cpuUsage();
    tableInTabs(`x\ty\n${'"a"\n'.repeat(400_000)}`);
    expect(process.cpuUsage(start).user / 1000).toBeLessThan(3000); // Not the clock, which also counts what else the Mac does.
  });
  test('text that only holds a tab is no table', () => {
    for (const text of ['a\tb', 'a\tb\nplain', 'one\ntwo', '\tif\n\t\tfoo', '\tif a\n\t\tfoo\n\tend', '']) expect(tableInTabs(text)).toBeNull();
    expect(cellsIn(data({ 'text/plain': 'word' }))).toEqual({ cells: [['word']], isTable: false });
  });
  test('a table with an empty corner, and one with longer rows, come in whole', () => {
    expect(tableInTabs('\tJan\tFeb\nSales\t1\t2\nCost\t3\t4\n')).toEqual({ headers: ['', 'Jan', 'Feb'], rows: [['Sales', '1', '2'], ['Cost', '3', '4']] });
    expect(tableInTabs('a\tb\n1\t2\t3')).toEqual({ headers: ['a', 'b', ''], rows: [['1', '2', '3']] });
    expect(tableAt(['| a | b |', '|---|---|', '| 1 | 2 | 3 |'], 0, true)?.data).toEqual({ headers: ['a', 'b', ''], rows: [['1', '2', '3']] });
  });
  test('pasted Markdown tables are written out in full, but not in code', () => {
    expect(tidied('x\n\na | b\n-|:-:\n1 | 2 | 3\n\ny')).toBe('x\n\n| a | b |  |\n| --- | :-: | --- |\n| 1 | 2 | 3 |\n\ny');
    expect(tidied('```\na|b\n-|-\n```')).toBe('```\na|b\n-|-\n```');
    expect(tidied(`|${'a|'.repeat(21)}\n|${'-|'.repeat(21)}`)).toBeNull();
  });
  test('a table that is too large is refused as a whole', () => {
    const notices: string[] = [], stop = onNotice((message) => void notices.push(message));
    const row = (width: number) => Array.from({ length: width }, (_, at) => `c${at}`).join('\t');
    const html = (cells: string) => `<table><tr>${cells}</tr><tr><td>1</td></tr></table>`;
    expect(isRefused(tableInTabs(`${row(20)}\n${row(20)}`)!)).toBe(false);
    expect(isRefused(tablesInHtml(html('<td colspan="1000">x</td>'))[0]!)).toBe(false);
    expect(notices).toEqual([]);
    for (const table of [tableInTabs(`${row(21)}\n${row(21)}`), tableInTabs(Array(502).fill(row(2)).join('\n')), tablesInHtml(html('<td>x</td>'.repeat(21)))[0]]) expect(isRefused(table!)).toBe(true);
    expect(new Set(notices)).toEqual(new Set([t('tableTooLarge', { rows: 500, columns: 20 })]));
    expect(isRefused(tableInTabs(`a\tb\n1\t${'x'.repeat(5001)}`)!)).toBe(true);
    expect(isRefused(tableInTabs(`a\t${'x'.repeat(501)}\n1\t2`)!)).toBe(true);
    expect(notices.at(-1)).toContain('5000');
    stop();
  });
  test('tables on web pages keep their formatting, and spans keep their place', () => {
    const [table] = tablesInHtml('<table><tr><th colspan="2">Head</th></tr><tr><td rowspan="2"><b>a</b> <a href="https://example.com">l</a><script>x()</script></td><td>1<br>2</td></tr><tr><td><a href="javascript:x()">3</a></td></tr></table>');
    expect(table).toEqual({ headers: ['Head', ''], rows: [['**a** [l](https://example.com)', '1\n2'], ['', '3']] });
    expect(tablesInHtml('<table role="presentation"><tr><td>x</td></tr></table>')).toEqual([]);
  });
});

describe('HTML', () => {
  test('nothing in a document can become code', () => {
    const html = documentHtml(readMarkdown('# <img src=x onerror=a()>\n\n[x](javascript:a()) `<b>`\n\n| <script> |\n| --- |\n| "\'& |'));
    expect(html).not.toMatch(/<script|<img|javascript:|<b>/);
  });
  test('links to files are links, and what a browser would run is not', () => {
    const links = (address: string) => documentHtml(readMarkdown(`[a](<${address}>)`)).match(/<a href="[^"]*"/)?.[0] ?? '';
    for (const file of ['plan.md', '../files/my%20plan.md?x=1', '#part', 'https://example.com/a']) expect(links(file)).toBe(`<a href="${file}"`);
    for (const bad of ['javascript:a()', 'java\tscript:a()', '\tjavascript:a()', '\u0001javascript:a()', 'JavaScript:a()', 'data:text/html,x', 'vbscript:x', 'file:///etc', 'blob:x', '//example.com', '\\\\example.com', '/\t/example.com', 'https://a:b@example.com']) expect(links(bad)).toBe('');
  });
  test('blocks', () => {
    expect(documentHtml(readMarkdown('## A **b**\n\n- [x] c\n    - d\n\n<details open>\n<summary>T</summary>\n\nx\n\n</details>\n\n---'))).toMatchSnapshot();
    expect(documentHtml(readMarkdown('0. a'))).toContain('<ol start="0">');
    expect(tableHtml(['a'], [['[x](https://example.com)']])).toContain('<a href="https://example.com">x</a>');
    expect(cellHtml('2026-05-01', 'date')).not.toBe('2026-05-01');
  });
});

test('find ignores case and accents, and crosses formatting but not blocks', () => {
  const page = document.createElement('div');
  page.innerHTML = '<p>Cr<b>ème</b> brûlée</p><p>creme<br>bru</p><button>creme</button>';
  document.body.append(page);
  expect(matchesIn(page, 'CREME').map(String)).toEqual(['Crème', 'creme']);
  expect(matchesIn(page, 'brulee').map(String)).toEqual(['brûlée']);
  expect(matchesIn(page, 'bruleecreme')).toEqual([]);
  expect(matchesIn(page, '')).toEqual([]);
});

test('formatting in a cell', () => {
  document.body.innerHTML = '<div class="table-block"><textarea></textarea></div>';
  const field = document.querySelector('textarea')!;
  const after = (mark: Parameters<typeof markCell>[1]) => (markCell(field, mark), field.value);
  field.value = 'one two';
  field.setSelectionRange(3, 7);
  expect(after('bold')).toBe('one **two**');
  expect(after('italic')).toBe('one ***two***');
  expect(after('bold')).toBe('one *two*');
  expect(after('italic')).toBe('one two');
  expect(after('underline')).toBe('one <u>two</u>');
  expect(field.value.slice(field.selectionStart, field.selectionEnd)).toBe('two');
});
