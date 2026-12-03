// Мини-заглушка supabase-js для теста: данные берутся из globalThis.__db
// deno-lint-ignore-file no-explicit-any
export function createClient(_url?: string, _key?: string) {
  return {
    from(table: string) {
      const filters: ((r: any) => boolean)[] = [];
      const b: any = {
        select: () => b,
        eq: (c: string, v: unknown) => (filters.push((r) => r[c] === v), b),
        in: (c: string, vs: unknown[]) => (filters.push((r) => vs.includes(r[c])), b),
        not: (c: string, _op: string, v: unknown) => (filters.push((r) => r[c] !== v), b),
        maybeSingle: () => Promise.resolve({ data: rows()[0] ?? null }),
        then: (res: any) => Promise.resolve({ data: rows() }).then(res),
      };
      const rows = () => ((globalThis as any).__db[table] ?? []).filter((r: any) => filters.every((f) => f(r)));
      return b;
    },
  };
}
