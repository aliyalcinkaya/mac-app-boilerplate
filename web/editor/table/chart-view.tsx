import { ChartArea, ChartColumn, ChartLine, ChartPie, ChevronRight, Table2, type LucideIcon } from 'lucide-react';
import { useLayoutEffect, useMemo, useRef, useState, type PointerEvent } from 'react';
import { CHARTS, type ChartKind } from '../markdown/table';
import { t, type Text } from '../texts';
import { MenuChoice, MenuChoices } from '../ui/menu';
import { canDraw, chartData, drawChart, seriesColor, valueText } from './chart';
import type { Format } from './format';

const NAMES: Record<ChartKind, [Text, LucideIcon]> = { bar: ['barChart', ChartColumn], line: ['lineChart', ChartLine], area: ['areaChart', ChartArea], pie: ['pieChart', ChartPie] };

/** What a table can be shown as. */
export function ChartChoices({ kind, onChoose }: { kind?: ChartKind; onChoose: (kind?: ChartKind) => void }) {
  return (
    <MenuChoices value={kind ?? ''} onValueChange={(next) => onChoose((next || undefined) as ChartKind | undefined)}>
      <MenuChoice value=""><Table2 aria-hidden />{t('table')}</MenuChoice>
      {CHARTS.map((one) => {
        const [name, Icon] = NAMES[one];
        return <MenuChoice key={one} value={one}><Icon aria-hidden />{t(name)}</MenuChoice>;
      })}
    </MenuChoices>
  );
}

type Props = { kind: ChartKind; headers: string[]; rows: string[][]; columns: Format[]; isOpen: boolean; onOpen: (open: boolean) => void };

/** The rows on screen as a chart, with the values under the pointer. */
export function ChartView({ kind, headers, rows, columns, isOpen, onOpen }: Props) {
  const box = useRef<HTMLDivElement>(null);
  const [width, setWidth] = useState(640);
  const [over, setOver] = useState<number | null>(null);
  useLayoutEffect(() => {
    const measure = () => setWidth(Math.max(240, Math.floor(box.current?.clientWidth || 640)));
    const watcher = new ResizeObserver(measure);
    watcher.observe(box.current!);
    measure();
    return () => watcher.disconnect();
  }, []);
  const data = useMemo(() => chartData(headers, rows, columns), [headers, rows, columns]);
  const drawn = useMemo(() => (canDraw(kind, data) ? drawChart(kind, data, width) : null), [kind, data, width]);

  function point(event: PointerEvent) {
    if (!drawn?.xs.length) return setOver(null);
    const x = event.clientX - box.current!.getBoundingClientRect().left;
    setOver(drawn.xs.reduce((best, one, at) => (Math.abs(one - x) < Math.abs(drawn.xs[best]! - x) ? at : best), 0));
  }
  const x = over === null ? undefined : drawn?.xs[over];
  return (
    <div className="chart">
      <div ref={box} className="chart-box" onPointerMove={point} onPointerLeave={() => setOver(null)}>
        {drawn ? <div dangerouslySetInnerHTML={{ __html: drawn.svg }} /> : <p className="chart-empty">{t(kind === 'pie' && data ? 'pieNeedsNumbers' : 'chartNeedsNumbers')}</p>}
        {drawn && data && over !== null && x !== undefined && (
          <>
            {kind !== 'bar' && <div className="chart-line" style={{ left: x, top: drawn.top, height: drawn.bottom - drawn.top }} />}
            <div className="chart-values" style={{ top: drawn.top, ...(x > width / 2 ? { right: width - x + 14 } : { left: x + 14 }) }}>
              <span>{data.places[over]}</span>
              {data.series.map((one, at) => {
                const value = one.values[over];
                return value === null || value === undefined ? null : (
                  <div key={one.column}>
                    {data.series.length > 1 && <><i style={{ background: seriesColor(at) }} /><span>{one.name}</span></>}
                    <strong>{valueText(data, value)}</strong>
                  </div>
                );
              })}
            </div>
          </>
        )}
      </div>
      {data && data.left > 0 && kind !== 'pie' && <p className="chart-note">{t('seriesLeft', { count: data.series.length })}</p>}
      <button type="button" className="chart-table" aria-expanded={isOpen} onClick={() => onOpen(!isOpen)}><ChevronRight aria-hidden />{t('chartNumbers')}</button>
    </div>
  );
}
