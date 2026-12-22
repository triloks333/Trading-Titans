-- Applied live on 16 Dec 2026; recorded here so the repo matches the database.

-- Stock search ("tata%") walked the symbol btree in order and filtered ~321k
-- rows (9 s, statement timeouts). Without the btree the planner uses the
-- trigram index (under 0.5 s); equality lookups use the hash index.
create index if not exists idx_instruments_symbol_hash on public.instruments using hash (symbol);
drop index if exists public.idx_instruments_symbol;

-- refresh-quotes: symbols with no price anywhere (SME listings Yahoo lacks)
-- are retried once an hour after 5 failures, instead of every minute.
create table if not exists public.quote_failures (
  symbol text not null,
  market text not null,
  fail_count int not null default 1,
  last_failed_at timestamptz not null default now(),
  last_error text,
  primary key (symbol, market)
);
alter table public.quote_failures enable row level security;
revoke all on public.quote_failures from anon, authenticated;
comment on table public.quote_failures is 'refresh-quotes backoff: symbols whose quote lookup keeps failing for good.';
