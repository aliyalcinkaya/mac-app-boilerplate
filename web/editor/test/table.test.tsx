import './dom';
import { afterEach, beforeEach, describe, expect, test } from 'bun:test';

import { act, clipboard, Page, until } from './page';

let page: Page;
const find = <Type extends Element>(name: string) => document.querySelector<Type & HTMLElement>(name)!;
const cell = (row: number, column: number) => find(`[data-pos="${row}:${column}"] :is(textarea, [data-shown])`);
/** The first column, as it is on screen. */
const names = () => [...document.querySelectorAll('td[data-pos$=":0"]')].map((one) => one.querySelector('textarea')?.value ?? one.textContent);
const press = (target: Element, key: string) => act(() => target.dispatchEvent(new KeyboardEvent('keydown', { key, bubbles: true, cancelable: true })));
/** Replaces the text of the field that has the cursor. In this page React hears of it with the key. */
const put = (change: (text: string) => string) =>
  act(() => {
    const field = document.activeElement as HTMLTextAreaElement;
    Object.getOwnPropertyDescriptor(HTMLTextAreaElement.prototype, 'value')!.set!.call(field, change(field.value));
    field.dispatchEvent(new Event('input', { bubbles: true }));
    field.dispatchEvent(new KeyboardEvent('keyup', { bubbles: true }));
  });
/** One letter at a time, into whichever cell has the cursor by then. */
async function write(letters: string) {
  for (const letter of letters) await put((text) => text + letter);
}
async function choose(label: string) {
  const item = await until(label, () => [...document.querySelectorAll<HTMLElement>('[role="option"]')].find((one) => one.textContent === label));
  await act(() => item.click());
}

afterEach(() => page.close());

describe('writing in a sorted table', () => {
  beforeEach(async () => {
    page = await Page.open('| Who | Points |\n|---|---|\n| Dora | 4 |\n| Anna | 1 |\n| Carl | 3 |\n| Bill | 2 |');
    await act(() => find('th .column-menu').click());
    await choose('A to Z');
  });
  test('goes into the row it started in', async () => {
    expect(names()).toEqual(['Anna', 'Bill', 'Carl', 'Dora']);
    await act(() => cell(1, 0).click());
    await put(() => '');
    await write('Zoe');
    expect(names()).toEqual(['Zoe', 'Bill', 'Carl', 'Dora']);
    expect(page.markdown).toContain('| Dora | 4 |\n| Zoe | 1 |\n| Carl | 3 |\n| Bill | 2 |');
  });
  test('a new row keeps its place at the end', async () => {
    await act(() => find('.table-edge.bottom').click());
    await write('Adam');
    expect(names()).toEqual(['Anna', 'Bill', 'Carl', 'Dora', 'Adam']);
    expect(page.markdown).toEndWith('| Bill | 2 |\n| Adam |  |');
  });
  test('the rows are in order again once the cursor leaves the table', async () => {
    await act(() => cell(4, 0).click());
    await put(() => 'Aaron');
    // The cursor still stands on the cell when nobody writes in it, and Delete empties that one.
    await press(document.activeElement!, 'Escape');
    expect(names()).toEqual(['Anna', 'Bill', 'Carl', 'Aaron']);
    await act(() => (document.activeElement as HTMLElement).blur());
    expect(names()).toEqual(['Aaron', 'Anna', 'Bill', 'Carl']);
  });
});

describe('copying and pasting cells', () => {
  /** Copies from one cell and pastes into another. */
  async function copy(from: HTMLElement, to: HTMLElement) {
    const copied = clipboard('copy');
    await act(() => from.dispatchEvent(copied));
    const event = clipboard('paste', Object.fromEntries([...copied.clipboardData!.types].map((type) => [type, copied.clipboardData!.getData(type)])));
    await act(() => to.dispatchEvent(event));
    return event;
  }
  test('one cell stays one cell, with its line breaks and quotes', async () => {
    page = await Page.open('| What | Color | More |\n| --- | --- | --- |\n| Paint | white<br>two coats |  |\n| "Alien" |  | Monday |');
    await copy(cell(1, 1), cell(1, 2));
    await copy(cell(2, 0), cell(2, 1));
    expect(page.markdown).toEndWith('| Paint | white<br>two coats | white<br>two coats |\n| "Alien" | "Alien" | Monday |');
  });
  test('lines without columns go into the cell that is being written', async () => {
    page = await Page.open('| What | Color |\n| --- | --- |\n| Paint | white |\n| Call | on Monday |');
    await act(() => cell(1, 1).click());
    const field = await until('the field', () => find<HTMLTextAreaElement>('[data-pos="1:1"] textarea'));
    const paste = async (types: Record<string, string>) => {
      const event = clipboard('paste', types);
      await act(() => field.dispatchEvent(event));
      return event.defaultPrevented;
    };
    // Left to the browser, which types it at the cursor.
    expect(await paste({ 'text/plain': 'two coats\nask for a receipt' })).toBe(false);
    expect(await paste({ 'text/plain': `a\n${'x'.repeat(5000)}` })).toBe(true);
    expect(page.markdown).toEndWith('| Paint | white |\n| Call | on Monday |');
    expect(await paste({ 'text/plain': 'a\nb', 'text/html': '<table><tr><td>a</td></tr><tr><td>b</td></tr></table>' })).toBe(true);
    expect(page.markdown).toEndWith('| Paint | a |\n| Call | b |');
  });
});
