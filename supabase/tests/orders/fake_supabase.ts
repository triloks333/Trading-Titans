// Just enough of supabase-js, over a real Postgres, to run the edge functions
// unchanged. Numbers come back as JSON numbers, as PostgREST sends them.
import pg from "npm:pg@8.13.1";

const pool = new pg.Pool({ host: Deno.env.get("PGHOST"), port: Number(Deno.env.get("PGPORT")), user: Deno.env.get("PGUSER"), database: Deno.env.get("PGDATABASE") ?? "orders_test", max: 10 });
export const sql = async (text: string, args: unknown[] = []) => (await pool.query(text, args)).rows;
export const close = () => pool.end();
const id = (c: string) => `"${c}"`;

class Query {
  op = "select"; cols = "*"; body: any = null; where: string[] = []; args: any[] = []; tail: string[] = []; lim = ""; one = false; conflict = ""; returning = false;
  constructor(private table: string) {}
  private arg(v: unknown) { this.args.push(v); return `$${this.args.length}`; }
  select(c = "*") { this.returning = true; if (this.op === "select") this.cols = c; return this; }
  insert(b: any) { this.op = "insert"; this.body = Array.isArray(b) ? b : [b]; return this; }
  upsert(b: any, o: any) { this.insert(b); this.conflict = o.onConflict; return this; }
  update(b: any) { this.op = "update"; this.body = b; return this; }
  delete() { this.op = "delete"; return this; }
  eq(c: string, v: unknown) { this.where.push(`${id(c)} = ${this.arg(v)}`); return this; }
  neq(c: string, v: unknown) { this.where.push(`${id(c)} <> ${this.arg(v)}`); return this; }
  gt(c: string, v: unknown) { this.where.push(`${id(c)} > ${this.arg(v)}`); return this; }
  in(c: string, v: unknown[]) { this.where.push(`${id(c)} = any(${this.arg(v)})`); return this; }
  like(c: string, v: string) { this.where.push(`${id(c)} like ${this.arg(v)}`); return this; }
  order(c: string, o?: any) { this.tail.push(`${id(c)} ${o?.ascending === false ? "desc" : "asc"}`); return this; }
  limit(n: number) { this.lim = ` limit ${n}`; return this; }
  maybeSingle() { this.one = true; return this; }
  single() { this.one = true; return this; }
  async run() {
    try {
      const w = () => this.where.length ? ` where ${this.where.join(" and ")}` : "";
      let q = "";
      if (this.op === "select") q = `select * from ${this.table}${w()}${this.tail.length ? ` order by ${this.tail.join(",")}` : ""}${this.lim}`;
      if (this.op === "delete") q = `delete from ${this.table}${w()} returning *`;
      if (this.op === "update") {
        const set = Object.entries(this.body).filter(([, v]) => v !== undefined).map(([k, v]) => `${id(k)} = ${this.arg(v)}`);
        q = `update ${this.table} set ${set.join(",")}${w()} returning *`;
      }
      if (this.op === "insert") {
        const keys = Object.keys(this.body[0]).filter((k) => this.body[0][k] !== undefined);
        q = `insert into ${this.table} (${keys.map(id)}) values ${this.body.map((r: any) => `(${keys.map((k) => this.arg(r[k]))})`)}` +
          (this.conflict ? ` on conflict (${this.conflict}) do update set ${keys.map((k) => `${id(k)} = excluded.${id(k)}`)}` : "") + " returning *";
      }
      const isWrite = this.op !== "select";
      const text = isWrite ? `with x as (${q}) select to_jsonb(x) j from x` : `select to_jsonb(x) j from (${q}) x`;
      const rows = (await pool.query(text, this.args)).rows.map((r: any) => r.j);
      return { data: this.one ? rows[0] ?? null : rows, error: null };
    } catch (e) { return { data: null, error: { message: (e as Error).message } }; }
  }
  then(ok: any, bad: any) { return this.run().then(ok, bad); }
}

export function createClient(_url: string, _key: string, opts?: any) {
  // The tests use the user's id as their token.
  const token = String(opts?.global?.headers?.Authorization ?? "").replace("Bearer ", "");
  return {
    auth: { admin: {}, getUser: () => Promise.resolve({ data: { user: token ? { id: token } : null }, error: null }) },
    from: (t: string) => new Query(t),
    rpc: async (fn: string, a: Record<string, unknown>) => {
      try {
        const k = Object.keys(a);
        const rows = await sql(`select to_jsonb(${fn}(${k.map((n, i) => `${n} => $${i + 1}`)})) j`, Object.values(a));
        return { data: rows[0]?.j ?? null, error: null };
      } catch (e) { return { data: null, error: { message: (e as Error).message } }; }
    },
  };
}
