// @vitest-environment node
// Runs `data_query` against the real DuckDB wasm package at the pinned
// version, through its blocking Node build: a CSV and a Parquet file read
// the way the app reads them, with the result a caller gets (#1157).
import { rmSync } from 'node:fs';
import { createRequire } from 'node:module';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { describe, expect, it } from 'vitest';
import { fakeBackend, fakeServices } from '../test/fakes';
import { createAgentDataQuery } from './agent-data';
import { takeBatches, type ArrowLike, type Engine } from './parquet';

// eslint-disable-next-line @typescript-eslint/no-explicit-any
type Blocking = any;
const require = createRequire(import.meta.url);

async function nodeEngine(): Promise<{ engine: Engine; db: Blocking; conn: Blocking }> {
  const duckdb: Blocking = require('@duckdb/duckdb-wasm/dist/duckdb-node-blocking.cjs');
  const bundle = {
    mainModule: require.resolve('@duckdb/duckdb-wasm/dist/duckdb-mvp.wasm'),
    mainWorker: '',
  };
  const db = await duckdb.createDuckDB(
    { mvp: bundle },
    new duckdb.VoidLogger(),
    duckdb.NODE_RUNTIME,
  );
  await db.instantiate(() => {});
  const conn = db.connect();
  return {
    db,
    conn,
    engine: {
      register: (name, bytes) => db.registerFileBuffer(name, bytes),
      query: sql => conn.query(sql) as ArrowLike,
      // As openEngine streams, over the blocking build's connection.
      stream: async (sql, maxRows) => {
        const reader = await conn.send(sql, true);
        return takeBatches(reader, maxRows);
      },
    },
  };
}

function backendWith(files: Record<string, string | Uint8Array>) {
  const fake = fakeServices({ '': [] });
  fake.contents.get.mockImplementation((async (path: string, opts?: { content?: boolean }) => {
    const f = files[path];
    if (f === undefined) throw Object.assign(new Error('nf'), { response: { status: 404 } });
    const bytes = typeof f === 'string' ? new TextEncoder().encode(f) : f;
    if (opts?.content === false) return { path, name: path, type: 'file', size: bytes.length };
    const content = typeof f === 'string' ? f : Buffer.from(f).toString('base64');
    return {
      path,
      name: path,
      type: 'file',
      format: typeof f === 'string' ? 'text' : 'base64',
      content,
    };
  }) as never);
  return fakeBackend(fake.services, { kind: 'browser' });
}

function hookWith(engine: Engine, files: Record<string, string | Uint8Array>) {
  return createAgentDataQuery({
    backend: () => backendWith(files),
    notebookFolder: () => 'work',
    workspaceRoot: () => 'work',
    openEngine: async () => engine,
  });
}

describe('data_query on the real DuckDB', () => {
  it('describes and queries a CSV, counting all its rows and showing nulls as NULL', async () => {
    const { engine } = await nodeEngine();
    const hook = hookWith(engine, {
      'work/data/moons.csv': 'name,radius\nIo,1821.6\nEuropa,\n',
    });

    const described = await hook(`describe 'data/moons.csv'`, { maxRows: 20 });
    expect(described).toMatchObject({ total: 2, files: ['work/data/moons.csv'] });
    if (described === 'unavailable') throw new Error('DuckDB should be available');
    expect(described.columns.map(column => column.name)).toEqual([
      'column_name',
      'column_type',
      'null',
      'key',
      'default',
      'extra',
    ]);
    expect(described.rows.map(row => row[0])).toEqual(['name', 'radius']);
    expect(described.rows.map(row => row[1])).toEqual(['VARCHAR', 'DOUBLE']);

    const sample = await hook(`select name, radius from 'data/moons.csv' order by name`, {
      maxRows: 20,
    });
    expect(sample).toMatchObject({
      columns: [
        { name: 'name', type: 'VARCHAR' },
        { name: 'radius', type: 'DOUBLE' },
      ],
      rows: [
        ['Europa', 'NULL'],
        ['Io', '1821.6'],
      ],
      total: 2,
      files: ['work/data/moons.csv'],
    });
  });

  it('shows the first max_rows rows of a bigger result and the count of the whole', async () => {
    const { engine } = await nodeEngine();
    const hook = hookWith(engine, { 'work/moons.csv': 'name\nIo\nEuropa\nGanymede\n' });
    const result = await hook(`select name from 'moons.csv' order by name`, { maxRows: 2 });
    expect(result).toMatchObject({
      rows: [['Europa'], ['Ganymede']],
      total: 3,
      files: ['work/moons.csv'],
    });
  });

  it('queries a Parquet file', async () => {
    const { engine, db, conn } = await nodeEngine();
    const file = join(tmpdir(), `ganymede-ui-data-${process.pid}.parquet`);
    conn.query(
      `copy (select i::bigint as id, 'p' || i as name from range(4) t(i)) to '${file}' (format parquet)`,
    );
    const parquet: Uint8Array = db.copyFileToBuffer(file).slice();
    rmSync(file, { force: true });

    const hook = hookWith(engine, { 'work/data/p.parquet': parquet });
    const result = await hook(`select id, name from 'data/p.parquet' order by id`, {
      maxRows: 20,
    });
    expect(result).toMatchObject({
      columns: [
        { name: 'id', type: 'BIGINT' },
        { name: 'name', type: 'VARCHAR' },
      ],
      rows: [
        ['0', 'p0'],
        ['1', 'p1'],
        ['2', 'p2'],
        ['3', 'p3'],
      ],
      total: 4,
      files: ['work/data/p.parquet'],
    });
  });

  it('refuses a write on the real engine', async () => {
    const { engine } = await nodeEngine();
    const hook = hookWith(engine, { 'work/moons.csv': 'name\nIo\n' });
    await expect(
      hook(`copy (select 1) to 'write.csv' (format csv)`, { maxRows: 20 }),
    ).rejects.toThrow('data_query only reads: COPY is not allowed.');
  });
});
